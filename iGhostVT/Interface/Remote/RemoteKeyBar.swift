//
//  RemoteKeyBar.swift
//  Ghost Remote
//
//  The Ghost Remote keyboard bar: Select All, Copy, Paste, Img+, IPA+,
//  Esc, Tab, Ctrl, Ctrl+C, Ctrl+D, Ctrl+L and the four arrow keys.
//

#if os(iOS) && !targetEnvironment(macCatalyst) && GHOST_REMOTE
    import GhosttyTerminal
    import UIKit

    @MainActor
    final class RemoteKeyBar: UIView {
        var onSelectAll: (() -> Void)?
        var onCopy: (() -> Void)?
        var onPaste: (() -> Void)?
        var onImage: (() -> Void)?
        var onIPA: (() -> Void)?
        var onKey: ((TerminalKeyPress) -> Void)?

        private static let barHeight: CGFloat = 52
        private let scrollView = UIScrollView()
        private let stack = UIStackView()
        private var ctrlButton: UIButton?
        private var ctrlArmed = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            autoresizingMask = [.flexibleWidth]
            backgroundColor = .secondarySystemBackground
            setUp()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: UIView.noIntrinsicMetric, height: Self.barHeight)
        }

        private func setUp() {
            let hairline = UIView()
            hairline.backgroundColor = .separator
            hairline.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hairline)

            scrollView.translatesAutoresizingMaskIntoConstraints = false
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.alwaysBounceHorizontal = true
            addSubview(scrollView)

            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            scrollView.addSubview(stack)

            NSLayoutConstraint.activate([
                hairline.topAnchor.constraint(equalTo: topAnchor),
                hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
                hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
                hairline.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
                scrollView.topAnchor.constraint(equalTo: topAnchor, constant: 1),
                scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
                scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
                stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
                stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
                stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            ])
            buildItems()
        }

        private func buildItems() {
            addAction(title: "Select All", accessibility: "Select All") { [weak self] in
                self?.onSelectAll?()
            }
            addAction(title: "Copy", accessibility: "Copy") { [weak self] in
                self?.onCopy?()
            }
            addAction(title: "Paste", accessibility: "Paste") { [weak self] in
                self?.onPaste?()
            }
            addAction(
                title: "Img+",
                symbol: "photo.on.rectangle",
                accessibility: "Img+: choose and upload an image",
            ) { [weak self] in
                self?.onImage?()
            }
            addAction(
                title: "IPA+",
                symbol: "shippingbox.and.arrow.backward",
                accessibility: "IPA+: choose and upload an IPA",
            ) { [weak self] in
                self?.onIPA?()
            }
            addDivider()
            addKey(title: "Esc", accessibility: "Escape", press: TerminalKeyPress(.escape))
            addKey(title: "Tab", accessibility: "Tab", press: TerminalKeyPress(.tab))
            ctrlButton = addAction(title: "Ctrl", accessibility: "Control") { [weak self] in
                self?.toggleControl()
            }
            addKey(
                title: "Ctrl+C",
                accessibility: "Control C",
                press: TerminalKeyPress(.c, modifiers: .ctrl),
                alwaysWithControl: true,
            )
            addKey(
                title: "Ctrl+D",
                accessibility: "Control D",
                press: TerminalKeyPress(.d, modifiers: .ctrl),
                alwaysWithControl: true,
            )
            addKey(
                title: "Ctrl+L",
                accessibility: "Control L",
                press: TerminalKeyPress(.l, modifiers: .ctrl),
                alwaysWithControl: true,
            )
            addDivider()
            addKey(
                title: "",
                symbol: "arrow.left",
                accessibility: "Left Arrow",
                press: TerminalKeyPress(.arrowLeft),
            )
            addKey(
                title: "",
                symbol: "arrow.up",
                accessibility: "Up Arrow",
                press: TerminalKeyPress(.arrowUp),
            )
            addKey(
                title: "",
                symbol: "arrow.down",
                accessibility: "Down Arrow",
                press: TerminalKeyPress(.arrowDown),
            )
            addKey(
                title: "",
                symbol: "arrow.right",
                accessibility: "Right Arrow",
                press: TerminalKeyPress(.arrowRight),
            )
        }

        private func makeButton(title: String?, symbol: String?, accessibility: String) -> UIButton {
            var configuration = UIButton.Configuration.filled()
            configuration.baseBackgroundColor = .tertiarySystemFill
            configuration.baseForegroundColor = .label
            configuration.cornerStyle = .capsule
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
            configuration.title = title
            if let symbol {
                configuration.image = UIImage(
                    systemName: symbol,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold),
                )
                configuration.imagePadding = 4
            }
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .semibold)
                return outgoing
            }
            let button = UIButton(configuration: configuration)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.accessibilityLabel = accessibility
            button.heightAnchor.constraint(equalToConstant: 36).isActive = true
            return button
        }

        @discardableResult
        private func addAction(
            title: String?,
            symbol: String? = nil,
            accessibility: String,
            handler: @escaping @MainActor () -> Void,
        ) -> UIButton {
            let button = makeButton(title: title, symbol: symbol, accessibility: accessibility)
            button.addAction(UIAction { _ in handler() }, for: .touchUpInside)
            stack.addArrangedSubview(button)
            return button
        }

        private func addDivider() {
            let divider = UIView()
            divider.translatesAutoresizingMaskIntoConstraints = false
            divider.backgroundColor = .separator
            divider.widthAnchor.constraint(equalToConstant: 1).isActive = true
            divider.heightAnchor.constraint(equalToConstant: 24).isActive = true
            stack.addArrangedSubview(divider)
        }

        private func addKey(
            title: String,
            symbol: String? = nil,
            accessibility: String,
            press: TerminalKeyPress,
            alwaysWithControl: Bool = false,
        ) {
            addAction(
                title: title.isEmpty ? nil : title,
                symbol: symbol,
                accessibility: accessibility,
            ) { [weak self] in
                guard let self else { return }
                if alwaysWithControl {
                    setControl(false)
                    onKey?(press)
                    return
                }
                var press = press
                if ctrlArmed {
                    press.modifiers.insert(.ctrl)
                    setControl(false)
                }
                onKey?(press)
            }
        }

        private func toggleControl() {
            setControl(!ctrlArmed)
        }

        private func setControl(_ armed: Bool) {
            ctrlArmed = armed
            guard let ctrlButton else { return }
            var configuration = ctrlButton.configuration ?? .filled()
            configuration.baseBackgroundColor = armed ? .systemBlue : .tertiarySystemFill
            configuration.baseForegroundColor = armed ? .white : .label
            ctrlButton.configuration = configuration
            ctrlButton.accessibilityValue = armed ? "On" : "Off"
        }
    }
#endif
