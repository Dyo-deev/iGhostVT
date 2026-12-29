//
//  RemoteTransfer.swift
//  Ghost Remote
//
//  Img+ and IPA+ uploads to nova with progress, pause, resume and retry, and the panel that shows them.
//

#if os(iOS) && !targetEnvironment(macCatalyst) && GHOST_REMOTE
    import Foundation
    import GhosttyTerminal
    import PhotosUI
    import SwiftUI
    import UIKit
    import UniformTypeIdentifiers

    enum RemoteTransferKind: String, Sendable {
        case image
        case ipa

        var symbol: String {
            switch self {
            case .image: "photo"
            case .ipa: "shippingbox"
            }
        }

        var name: String {
            switch self {
            case .image: String(localized: "Image")
            case .ipa: String(localized: "IPA")
            }
        }
    }

    enum RemoteTransferPhase: Equatable, Sendable {
        case uploading
        case paused
        case finished
        case failed(String)
        case cancelled
    }

    struct RemoteTransferJob: Identifiable, Sendable {
        let id: UUID
        let kind: RemoteTransferKind
        let name: String
        let total: UInt64
        var sent: UInt64
        var phase: RemoteTransferPhase
    }

    /// One upload at a time per job. A job keeps its host upload id, so a retry asks the host
    /// where it stopped and continues from there instead of sending the whole file again.
    @MainActor
    final class RemoteTransferCenter: ObservableObject {
        static let shared = RemoteTransferCenter()
        /// The IPA+ limit: 500 MB.
        static let maximumIPABytes: UInt64 = 500 * 1024 * 1024

        @Published private(set) var jobs: [RemoteTransferJob] = []

        private final class Run {
            let jobID: UUID
            let uploadID: UInt64
            let fileURL: URL
            let name: String
            let size: UInt64
            let endpoint: DaemonEndpoint
            let gate: UploadPauseGate
            let onFinished: @MainActor (String) -> Void
            var task: Task<Void, Never>?
            var resumeFromHost = false

            init(
                jobID: UUID,
                uploadID: UInt64,
                fileURL: URL,
                name: String,
                size: UInt64,
                hostID: String,
                gate: UploadPauseGate,
                onFinished: @escaping @MainActor (String) -> Void,
            ) {
                self.jobID = jobID
                self.uploadID = uploadID
                self.fileURL = fileURL
                self.name = name
                self.size = size
                endpoint = .remote(hostID: hostID)
                self.gate = gate
                self.onFinished = onFinished
            }
        }

        private var runs: [UUID: Run] = [:]

        func start(
            fileURL: URL,
            name: String? = nil,
            kind: RemoteTransferKind,
            hostID: String,
            onFinished: @escaping @MainActor (String) -> Void,
        ) {
            let displayName = name ?? fileURL.lastPathComponent
            let size = Self.fileSize(of: fileURL)
            let jobID = UUID()
            if kind == .ipa, size > Self.maximumIPABytes {
                jobs.append(RemoteTransferJob(
                    id: jobID,
                    kind: kind,
                    name: displayName,
                    total: size,
                    sent: 0,
                    phase: .failed(String(localized: "The IPA is larger than 500 MB. Choose a smaller file.")),
                ))
                return
            }
            guard size > 0 else {
                jobs.append(RemoteTransferJob(
                    id: jobID,
                    kind: kind,
                    name: displayName,
                    total: 0,
                    sent: 0,
                    phase: .failed(String(localized: "The file is empty.")),
                ))
                return
            }
            jobs.append(RemoteTransferJob(
                id: jobID,
                kind: kind,
                name: displayName,
                total: size,
                sent: 0,
                phase: .uploading,
            ))
            let run = Run(
                jobID: jobID,
                uploadID: UInt64.random(in: 1 ... .max),
                fileURL: fileURL,
                name: displayName,
                size: size,
                hostID: hostID,
                gate: UploadPauseGate(),
                onFinished: onFinished,
            )
            runs[jobID] = run
            launch(run)
        }

        func pause(_ id: UUID) {
            guard let run = runs[id], let index = jobs.firstIndex(where: { $0.id == id }),
                  jobs[index].phase == .uploading else { return }
            run.gate.pause()
            jobs[index].phase = .paused
        }

        func resume(_ id: UUID) {
            guard let run = runs[id], let index = jobs.firstIndex(where: { $0.id == id }),
                  jobs[index].phase == .paused else { return }
            run.gate.resume()
            jobs[index].phase = .uploading
        }

        func retry(_ id: UUID) {
            guard let run = runs[id], let index = jobs.firstIndex(where: { $0.id == id }) else { return }
            if case .failed = jobs[index].phase {} else { return }
            jobs[index].phase = .uploading
            launch(run)
        }

        func cancel(_ id: UUID) {
            guard let run = runs[id], let index = jobs.firstIndex(where: { $0.id == id }) else { return }
            run.gate.resume()
            run.task?.cancel()
            run.task = nil
            jobs[index].phase = .cancelled
            runs[id] = nil
        }

        func dismiss(_ id: UUID) {
            if let run = runs[id] {
                run.gate.resume()
                run.task?.cancel()
                runs[id] = nil
            }
            jobs.removeAll { $0.id == id }
        }

        private func launch(_ run: Run) {
            let resumeFromHost = run.resumeFromHost
            run.resumeFromHost = true
            run.gate.resume()
            let endpoint = run.endpoint
            let uploadID = run.uploadID
            let pauseGate = run.gate
            let fileURL = run.fileURL
            let name = run.name
            let size = run.size
            let jobID = run.jobID
            run.task = Task { [weak self] in
                let upload = DaemonFileUpload(
                    endpoint: endpoint,
                    file: fileURL,
                    name: name,
                    size: size,
                    id: uploadID,
                    resumeFromHost: resumeFromHost,
                    pauseGate: pauseGate,
                ) { sent in
                    Task { @MainActor in
                        RemoteTransferCenter.shared.noteProgress(jobID, sent: sent)
                    }
                }
                do {
                    let path = try await upload.run()
                    self?.finish(jobID, path: path)
                } catch is CancellationError {
                    // cancel() already moved the job.
                } catch {
                    self?.fail(jobID, message: error.localizedDescription)
                }
            }
        }

        private func noteProgress(_ id: UUID, sent: UInt64) {
            guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
            guard jobs[index].phase == .uploading || jobs[index].phase == .paused else { return }
            jobs[index].sent = min(max(jobs[index].sent, sent), jobs[index].total)
        }

        private func finish(_ id: UUID, path: String) {
            guard let run = runs[id], let index = jobs.firstIndex(where: { $0.id == id }) else { return }
            runs[id] = nil
            jobs[index].sent = jobs[index].total
            jobs[index].phase = .finished
            run.onFinished(path)
        }

        private func fail(_ id: UUID, message: String) {
            guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
            guard jobs[index].phase != .cancelled else { return }
            jobs[index].phase = .failed(message)
        }

        private static func fileSize(of url: URL) -> UInt64 {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            return (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
        }
    }

    // MARK: - TerminalTab wiring

    extension TerminalTab {
        func presentRemoteImagePicker() {
            guard let presenter = remoteTopViewController else { return }
            RemotePickerPresenter.shared.pickImage(from: presenter) { [weak self] data, ext in
                self?.uploadRemoteImage(data: data, fileExtension: ext)
            }
        }

        func presentRemoteIPAPicker() {
            guard let presenter = remoteTopViewController else { return }
            RemotePickerPresenter.shared.pickIPA(from: presenter) { [weak self] url in
                self?.uploadRemoteIPA(at: url)
            }
        }

        func uploadRemoteImage(data: Data, fileExtension: String) {
            guard let hostID = remoteHostID else { return }
            let directory = Self.remoteUploadDirectory
            let ext = fileExtension.isEmpty ? "jpg" : fileExtension
            let name = "image-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).\(ext)"
            let url = directory.appendingPathComponent(name)
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                AppLog.warning(.drop, "image upload: could not write the picture: \(error.localizedDescription)")
                return
            }
            RemoteTransferCenter.shared.start(
                fileURL: url,
                name: name,
                kind: .image,
                hostID: hostID,
            ) { [weak self] path in
                self?.insertRemoteUploadPath(path)
            }
        }

        func uploadRemoteIPA(at url: URL) {
            guard let hostID = remoteHostID else { return }
            let name = url.lastPathComponent
            RemoteTransferCenter.shared.start(
                fileURL: url,
                name: name,
                kind: .ipa,
                hostID: hostID,
            ) { [weak self] path in
                self?.insertRemoteUploadPath(path)
            }
        }

        /// Puts the host path straight into the prompt, ready for the task text.
        func insertRemoteUploadPath(_ path: String) {
            attributes.noteDropped(paths: [path], isRemote: true)
            let text = DropContent.shellEscaped(path) + " "
            if let view = terminalView {
                view.paste(text: text)
                return
            }
            Task { @MainActor [weak self] in
                for _ in 0 ..< 20 where self?.terminalView == nil {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                self?.terminalView?.paste(text: text)
            }
        }

        private var remoteTopViewController: UIViewController? {
            guard let root = terminalView?.window?.rootViewController else { return nil }
            var top = root
            while let next = top.presentedViewController, !next.isBeingDismissed {
                top = next
            }
            return top
        }

        private static var remoteUploadDirectory: URL {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("GhostRemoteUploads", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        }
    }

    // MARK: - Pickers

    @MainActor
    final class RemotePickerPresenter: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
        static let shared = RemotePickerPresenter()

        private var imageCompletion: (@MainActor @Sendable (Data, String) -> Void)?
        private var ipaCompletion: (@MainActor @Sendable (URL) -> Void)?

        func pickImage(from presenter: UIViewController, completion: @escaping @MainActor @Sendable (Data, String) -> Void) {
            imageCompletion = completion
            var configuration = PHPickerConfiguration(photoLibrary: .shared())
            configuration.filter = .images
            configuration.selectionLimit = 1
            configuration.preferredAssetRepresentationMode = .current
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = self
            presenter.present(picker, animated: true)
        }

        func pickIPA(from presenter: UIViewController, completion: @escaping @MainActor @Sendable (URL) -> Void) {
            ipaCompletion = completion
            var types: [UTType] = []
            if let ipa = UTType(filenameExtension: "ipa") {
                types.append(ipa)
            }
            types.append(.zip)
            types.append(.data)
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
            picker.delegate = self
            picker.allowsMultipleSelection = false
            presenter.present(picker, animated: true)
        }

        // MARK: PHPickerViewControllerDelegate

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            let completion = imageCompletion
            imageCompletion = nil
            guard let provider = results.first?.itemProvider else { return }
            let type = provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                ? UTType.image.identifier
                : UTType.data.identifier
            let typeIdentifier = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) ?? type
            let ext = UTType(typeIdentifier)?.preferredFilenameExtension ?? "jpg"
            provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                guard let data else { return }
                Task { @MainActor in
                    completion?(data, ext)
                }
            }
        }

        // MARK: UIDocumentPickerDelegate

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            controller.dismiss(animated: true)
            let completion = ipaCompletion
            ipaCompletion = nil
            guard let url = urls.first else { return }
            completion?(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            controller.dismiss(animated: true)
            ipaCompletion = nil
        }
    }

    // MARK: - Panel

    struct RemoteTransferPanel: View {
        @ObservedObject var center = RemoteTransferCenter.shared

        var body: some View {
            if !center.jobs.isEmpty {
                VStack(spacing: 8) {
                    ForEach(center.jobs) { job in
                        RemoteTransferRow(job: job, center: center)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .frame(maxWidth: 540)
            }
        }
    }

    private struct RemoteTransferRow: View {
        let job: RemoteTransferJob
        @ObservedObject var center: RemoteTransferCenter

        var body: some View {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Image(systemName: job.kind.symbol)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(job.name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(statusText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    controls
                }
                ProgressView(value: fraction)
                    .tint(tint)
                HStack {
                    Text(sizeText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if case let .failed(message) = job.phase {
                        Text(message)
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 0.5),
            )
            .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
        }

        private var fraction: Double {
            guard job.total > 0 else { return 0 }
            return min(1, Double(job.sent) / Double(job.total))
        }

        private var tint: Color {
            switch job.phase {
            case .failed: .red
            case .paused: .orange
            case .finished: .green
            default: .accentColor
            }
        }

        private var statusText: String {
            switch job.phase {
            case .uploading:
                "Uploading \(Int((fraction * 100).rounded()))%"
            case .paused:
                "Paused \(Int((fraction * 100).rounded()))%"
            case .finished:
                String(localized: "On nova")
            case .failed:
                String(localized: "Failed")
            case .cancelled:
                String(localized: "Cancelled")
            }
        }

        private var sizeText: String {
            let sent = ByteCountFormatter.string(fromByteCount: Int64(job.sent), countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: Int64(job.total), countStyle: .file)
            return "\(sent) / \(total)"
        }

        @ViewBuilder
        private var controls: some View {
            switch job.phase {
            case .uploading:
                iconButton("pause.fill", label: "Pause upload") { center.pause(job.id) }
                iconButton("xmark", label: "Cancel upload") { center.cancel(job.id) }
            case .paused:
                iconButton("play.fill", label: "Resume upload") { center.resume(job.id) }
                iconButton("xmark", label: "Cancel upload") { center.cancel(job.id) }
            case .failed:
                iconButton("arrow.clockwise", label: "Retry upload") { center.retry(job.id) }
                iconButton("xmark", label: "Dismiss") { center.dismiss(job.id) }
            case .finished, .cancelled:
                iconButton("xmark", label: "Dismiss") { center.dismiss(job.id) }
            }
        }

        private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.caption.weight(.bold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(label)
        }
    }
#endif
