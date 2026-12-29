//
//  RemoteKeyBar.swift
//  Ghost Remote
//
//  The Ghost Remote keyboard bar: Select All, Copy, Paste, Img+, IPA+,
//  Esc, Tab, Ctrl, Ctrl+C, Ctrl+D, Ctrl+L and the four arrow keys.
//  Every key stays visible above the keyboard: keys wrap into rows that
//  fit the screen, so none is cut off at the edge.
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

        private static let keyHeight: CGFloat = 30
        private static let rowSpacing: CGFloat = 4
        private static let keySpacing: CGFloat = 3
        private static let sideMargin: CGFloat = 5
        private static let verticalPadding: CGFloat = 6
        private static let minimumKeyWidth: CGFloat = 30
        private static let horizontalPadding: CGFloat = 5
        private static let titleFont = UIFont.systemFont(ofSize: 11, weight: .semibold)
        private static let symbolConfiguration = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)

        private static let barFill = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.06, alpha: 1)
                : UIColor(white: 0.95, alpha: 1)
        }
        private static let keyFill = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 0.15, alpha: 1)
                : UIColor(white: 1, alpha: 1)
        }
        private static let keyStroke = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(white: 1, alpha: 0.24)
                : UIColor(white: 0, alpha: 0.16)
        }
        private static let imageFill = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.11, green: 0.64, blue: 0.34, alpha: 1)
                : UIColor.systemGreen
        }
        private static let ipaFill = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? UIColor(red: 0.49, green: 0.29, blue: 0.90, alpha: 1)
                : UIColor.systemPurple
        }

        private struct Item {
            let button: RemoteKeyButton
            let width: CGFloat
        }

        private var items: [Item] = []
        private let hairline = UIView()
        private var ctrlButton: RemoteKeyButton?
        private var ctrlArmed = false

        override init(frame: CGRect) {
            super.init(frame: frame)
            autoresizingMask = [.flexibleWidth]
            backgroundColor = Self.barFill
            setUp()
            if bounds.height < 1 {
                self.frame.size.height = height(forWidth: startingWidth())
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var intrinsicContentSize: CGSize {
            let width = bounds.width > 0 ? bounds.width : startingWidth()
            return CGSize(width: UIView.noIntrinsicMetric, height: height(forWidth: width))
        }

        override func sizeThatFits(_ size: CGSize) -> CGSize {
            let width = size.width > 0 ? size.width : startingWidth()
            return CGSize(width: size.width, height: height(forWidth: width))
        }

        private func startingWidth() -> CGFloat {
            if bounds.width > 0 {
                return bounds.width
            }
            if let width = window?.bounds.width, width > 0 {
                return width
            }
            return 390
        }

        private func setUp() {
            hairline.backgroundColor = .separator
            addSubview(hairline)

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
                accessibility: "Img+: choose and upload an image",
                fill: Self.imageFill,
                ink: .white,
            ) { [weak self] in
                self?.onImage?()
            }
            addAction(
                title: "IPA+",
                accessibility: "IPA+: choose and upload an IPA",
                fill: Self.ipaFill,
                ink: .white,
            ) { [weak self] in
                self?.onIPA?()
            }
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

        private func makeButton(
            title: String?,
            symbol: String?,
            accessibility: String,
            fill: UIColor,
            ink: UIColor,
            stroke: UIColor,
        ) -> RemoteKeyButton {
            let button = RemoteKeyButton(frame: .zero)
            button.setTitle(title, for: .normal)
            button.titleLabel?.font = Self.titleFont
            button.titleLabel?.lineBreakMode = .byClipping
            if let symbol {
                button.setImage(
                    UIImage(systemName: symbol, withConfiguration: Self.symbolConfiguration),
                    for: .normal,
                )
                button.imageView?.contentMode = .scaleAspectFit
            }
            button.accessibilityLabel = accessibility
            button.fill = fill
            button.ink = ink
            button.stroke = stroke
            button.applyLook()

            var width = Self.minimumKeyWidth
            if let title, !title.isEmpty {
                let textWidth = (title as NSString).size(withAttributes: [.font: Self.titleFont]).width
                width = max(Self.minimumKeyWidth, ceil(textWidth) + Self.horizontalPadding * 2)
            }
            items.append(Item(button: button, width: width))
            addSubview(button)
            return button
        }

        @discardableResult
        private func addAction(
            title: String?,
            symbol: String? = nil,
            accessibility: String,
            fill: UIColor? = nil,
            ink: UIColor? = nil,
            stroke: UIColor? = nil,
            handler: @escaping @MainActor () -> Void,
        ) -> RemoteKeyButton {
            let button = makeButton(
                title: title,
                symbol: symbol,
                accessibility: accessibility,
                fill: fill ?? Self.keyFill,
                ink: ink ?? .label,
                stroke: stroke ?? Self.keyStroke,
            )
            button.addAction(UIAction { _ in handler() }, for: .touchUpInside)
            return button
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
            ctrlButton.fill = armed ? .systemBlue : Self.keyFill
            ctrlButton.ink = armed ? .white : .label
            ctrlButton.stroke = armed ? .clear : Self.keyStroke
            ctrlButton.applyLook()
            ctrlButton.accessibilityValue = armed ? "On" : "Off"
        }

        /// Splits the keys into rows that each fit `width`, in order, with no key cut off.
        private func layoutRows(forWidth width: CGFloat) -> [[Item]] {
            let maxWidth = max(1, width - Self.sideMargin * 2)
            var rows: [[Item]] = []
            var row: [Item] = []
            var used: CGFloat = 0
            for item in items {
                let needed = row.isEmpty ? item.width : used + Self.keySpacing + item.width
                if !row.isEmpty, needed > maxWidth {
                    rows.append(row)
                    row = [item]
                    used = item.width
                } else {
                    row.append(item)
                    used = needed
                }
            }
            if !row.isEmpty {
                rows.append(row)
            }
            return rows
        }

        private func height(forWidth width: CGFloat) -> CGFloat {
            height(forRowCount: CGFloat(max(1, layoutRows(forWidth: width).count)))
        }

        private func height(forRowCount count: CGFloat) -> CGFloat {
            count * Self.keyHeight + max(0, count - 1) * Self.rowSpacing + Self.verticalPadding * 2
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let width = bounds.width
            guard width > 0 else { return }

            let rows = layoutRows(forWidth: width)
            let rowCount = CGFloat(max(1, rows.count))
            let contentHeight = height(forRowCount: rowCount)
            if abs(bounds.height - contentHeight) > 0.5, superview != nil {
                frame.size.height = contentHeight
                invalidateIntrinsicContentSize()
                superview?.setNeedsLayout()
            }

            let scale = window?.windowScene?.screen.scale ?? max(1, traitCollection.displayScale)
            hairline.frame = CGRect(x: 0, y: 0, width: width, height: 1 / scale)

            let bodyHeight = rowCount * Self.keyHeight + max(0, rowCount - 1) * Self.rowSpacing
            var y = max(Self.verticalPadding, (bounds.height - bodyHeight) / 2)
            for row in rows {
                let keysWidth = row.reduce(0) { $0 + $1.width } + CGFloat(max(0, row.count - 1)) * Self.keySpacing
                var x = max(Self.sideMargin, (width - keysWidth) / 2)
                for item in row {
                    item.button.frame = CGRect(
                        x: round(x),
                        y: round(y),
                        width: item.width,
                        height: Self.keyHeight,
                    )
                    item.button.applyLook()
                    x += item.width + Self.keySpacing
                }
                y += Self.keyHeight + Self.rowSpacing
            }
        }
    }

    @MainActor
    private final class RemoteKeyButton: UIButton {
        var fill: UIColor = .secondarySystemBackground
        var ink: UIColor = .label
        var stroke: UIColor = .separator

        func applyLook() {
            backgroundColor = fill
            setTitleColor(ink, for: .normal)
            tintColor = ink
            layer.cornerRadius = 7
            layer.cornerCurve = .continuous
            layer.borderWidth = 1
            layer.borderColor = stroke.resolvedColor(with: traitCollection).cgColor
        }

        override var isHighlighted: Bool {
            didSet { alpha = isHighlighted ? 0.55 : 1 }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.borderColor = stroke.resolvedColor(with: traitCollection).cgColor
        }
    }
#endif
