import AppKit

/// The bar at the top of the preview when remote content was blocked (PLAN.md §11.2), like Mail's:
/// "Remote images in this document are blocked." and a Load Remote Content button.
@MainActor
final class RemoteContentBar: NSVisualEffectView {
    static let height: CGFloat = 32

    var onLoad: (() -> Void)?

    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "Remote images in this document are blocked.")
    private let button = NSButton(title: "Load Remote Content", target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        material = .headerView
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Remote content blocked")

        icon.image = NSImage(systemSymbolName: "photo.badge.exclamationmark",
                             accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: NSFont.smallSystemFontSize + 1, weight: .regular)
        icon.setContentHuggingPriority(.required, for: .horizontal)

        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.target = self
        button.action = #selector(loadAction(_:))
        button.setContentCompressionResistancePriority(.required, for: .horizontal)

        let stack = NSStackView(views: [icon, label, NSView(), button])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let rule = NSBox()
        rule.boxType = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rule)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func loadAction(_ sender: Any?) { onLoad?() }
}
