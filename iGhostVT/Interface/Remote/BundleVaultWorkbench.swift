//
//  BundleVaultWorkbench.swift
//  Ghost Remote
//
//  The Dupishk / BundleVault workbench: load an IPA, inspect and edit its files with
//  `window.BVWorkbench` and the RPC console, rebuild it, run the BRAIN panel,
//  manage the GitHub key, and inspect the local key vault.
//

#if os(iOS) && !targetEnvironment(macCatalyst) && GHOST_REMOTE
    import UIKit
    import WebKit

    /// The key vault behind the workbench. The GitHub key is kept here as well as in the
    /// web view's storage, so it survives a cleared web cache.
    enum BundleVaultKeys {
        static let githubTokenKey = "bv_github_token"

        static var githubToken: String? {
            get {
                let value = UserDefaults.standard.string(forKey: githubTokenKey) ?? ""
                return value.isEmpty ? nil : value
            }
            set {
                let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if trimmed.isEmpty {
                    UserDefaults.standard.removeObject(forKey: githubTokenKey)
                } else {
                    UserDefaults.standard.set(trimmed, forKey: githubTokenKey)
                }
            }
        }

        static var maskedGithubToken: String {
            guard let token = githubToken else { return "Not set" }
            guard token.count > 8 else { return String(repeating: "•", count: token.count) }
            return "\(token.prefix(4))…\(token.suffix(4))"
        }

        /// A JSON string literal, safe to place in injected JavaScript.
        static func jsLiteral(_ value: String) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: [value]),
                  let array = String(data: data, encoding: .utf8),
                  array.count >= 2
            else { return "\"\"" }
            return String(array.dropFirst().dropLast())
        }
    }

    @MainActor
    final class BundleVaultWorkbenchController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate, WKDownloadDelegate {
        private var webView: WKWebView!
        private var destinations: [ObjectIdentifier: URL] = [:]

        override func viewDidLoad() {
            super.viewDidLoad()
            title = "Dupishk Workbench"
            view.backgroundColor = .systemBackground
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                systemItem: .done,
                primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) },
            )
            navigationItem.leftBarButtonItem = UIBarButtonItem(
                image: UIImage(systemName: "key"),
                primaryAction: UIAction { [weak self] _ in self?.showKeys() },
            )
            navigationItem.leftBarButtonItem?.accessibilityLabel = "Key Vault"

            let contentController = WKUserContentController()
            contentController.add(self, name: "bvNative")
            if let token = BundleVaultKeys.githubToken {
                let script = """
                try { localStorage.setItem('bv_github_token', \(BundleVaultKeys.jsLiteral(token))); } catch (e) {}
                """
                contentController.addUserScript(WKUserScript(
                    source: script,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: true,
                ))
            }
            let configuration = WKWebViewConfiguration()
            configuration.userContentController = contentController
            configuration.defaultWebpagePreferences.allowsContentJavaScript = true

            let webView = WKWebView(frame: .zero, configuration: configuration)
            webView.translatesAutoresizingMaskIntoConstraints = false
            webView.navigationDelegate = self
            webView.allowsBackForwardNavigationGestures = false
            self.webView = webView
            view.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            guard let url = Bundle.main.url(forResource: "BundleVault", withExtension: "html") else {
                showAlert(title: "Workbench missing", message: "BundleVault.html is not in this build.")
                return
            }
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }

        // MARK: - Native bridge

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "bvNative", let body = message.body as? [String: Any],
                  let action = body["action"] as? String else { return }
            switch action {
            case "token":
                BundleVaultKeys.githubToken = body["value"] as? String
            case "save":
                let name = (body["name"] as? String) ?? "Export.ipa"
                guard let base64 = body["base64"] as? String, let data = Data(base64Encoded: base64) else {
                    showAlert(title: "Save failed", message: "The rebuilt IPA data is missing.")
                    return
                }
                saveExport(data: data, name: name)
            case "keyInfo":
                let info: [String: Any] = [
                    "hasToken": BundleVaultKeys.githubToken != nil,
                    "masked": BundleVaultKeys.maskedGithubToken,
                ]
                if let json = try? JSONSerialization.data(withJSONObject: info),
                   let text = String(data: json, encoding: .utf8) {
                    let js = "window.bvNativeKeyInfo && window.bvNativeKeyInfo(\(text));"
                    webView.evaluateJavaScript(js, completionHandler: nil)
                }
            default:
                break
            }
        }

        private func saveExport(data: Data, name: String) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("BundleVaultExports", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let safeName = (name as NSString).lastPathComponent
                let url = directory.appendingPathComponent(safeName.isEmpty ? "Export.ipa" : safeName)
                try data.write(to: url, options: .atomic)
                presentExport(url)
            } catch {
                showAlert(title: "Save failed", message: error.localizedDescription)
            }
        }

        private func presentExport(_ url: URL) {
            let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let popover = sheet.popoverPresentationController {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
                popover.permittedArrowDirections = []
            }
            present(sheet, animated: true)
        }

        private func showKeys() {
            let message = "GitHub key: \(BundleVaultKeys.maskedGithubToken)\n\nOpen the Token Manager in the workbench to set or replace it."
            showAlert(title: "Key Vault", message: message)
        }

        private func showAlert(title: String, message: String) {
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            present(alert, animated: true)
        }

        // MARK: - WKNavigationDelegate

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void,
        ) {
            decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void,
        ) {
            decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            download.delegate = self
        }

        func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
            download.delegate = self
        }

        // MARK: - WKDownloadDelegate

        func download(
            _ download: WKDownload,
            decideDestinationUsing response: URLResponse,
            suggestedFilename: String,
            completionHandler: @escaping @MainActor @Sendable (URL?) -> Void,
        ) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("BundleVaultExports", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let safeName = (suggestedFilename as NSString).lastPathComponent
            let url = directory.appendingPathComponent(safeName.isEmpty ? "Export.ipa" : safeName)
            destinations[ObjectIdentifier(download)] = url
            completionHandler(url)
        }

        func downloadDidFinish(_ download: WKDownload) {
            guard let url = destinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
            Task { @MainActor [weak self] in
                self?.presentExport(url)
            }
        }

        func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
            destinations.removeValue(forKey: ObjectIdentifier(download))
            showAlert(title: "Download failed", message: error.localizedDescription)
        }
    }

#endif
