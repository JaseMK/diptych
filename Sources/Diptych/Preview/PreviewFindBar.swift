import AppKit

/// The find bar shown at the top of the preview in Preview-only mode: search field, match count,
/// previous/next, Match Case and Done. It only reports what the user did; `PreviewFinder` drives the
/// web page. Return = next, Shift-Return = previous, Esc = close.
@MainActor
final class PreviewFindBar: NSVisualEffectView, NSSearchFieldDelegate {
    static let height: CGFloat = 36

    var onQueryChange: (() -> Void)?
    var onStep: ((_ forward: Bool) -> Void)?
    var onClose: (() -> Void)?

    private let field = NSSearchField()
    private let countLabel = NSTextField(labelWithString: "")
    private let steps = NSSegmentedControl()
    private let matchCase = NSButton(checkboxWithTitle: "Match Case", target: nil, action: nil)
    private let done = NSButton(title: "Done", target: nil, action: nil)

    var searchString: String {
        get { field.stringValue }
        set { field.stringValue = newValue }
    }
    var caseSensitive: Bool { matchCase.state == .on }

    init() {
        super.init(frame: .zero)
        material = .headerView
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        setAccessibilityLabel("Find in preview")

        field.placeholderString = "Find in preview"
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.delegate = self
        field.target = self
        field.action = #selector(fieldAction(_:))   // the cancel (x) button clears and sends this
        field.controlSize = .regular
        field.setAccessibilityLabel("Find in preview")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        field.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)

        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        countLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.setAccessibilityLabel("Match count")

        steps.segmentCount = 2
        steps.trackingMode = .momentary
        steps.segmentStyle = .rounded
        steps.controlSize = .small
        steps.setImage(NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Previous match"), forSegment: 0)
        steps.setImage(NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Next match"), forSegment: 1)
        steps.setWidth(26, forSegment: 0)
        steps.setWidth(26, forSegment: 1)
        steps.setToolTip("Previous match (⇧⌘G)", forSegment: 0)
        steps.setToolTip("Next match (⌘G)", forSegment: 1)
        steps.target = self
        steps.action = #selector(stepAction(_:))

        matchCase.controlSize = .small
        matchCase.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        matchCase.target = self
        matchCase.action = #selector(matchCaseChanged(_:))

        done.bezelStyle = .rounded
        done.controlSize = .small
        done.target = self
        done.action = #selector(doneAction(_:))
        done.keyEquivalent = ""

        let stack = NSStackView(views: [field, countLabel, steps, matchCase, NSView(), done])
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
            countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
            rule.leadingAnchor.constraint(equalTo: leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Puts the cursor in the search field with its text selected, ready to type over.
    func focusField() {
        guard let window else { return }
        window.makeFirstResponder(field)
        field.selectText(nil)
    }

    /// Shows "3 of 12", "Not found" or nothing (no query).
    func showStatus(index: Int, count: Int, capped: Bool, hasQuery: Bool) {
        if !hasQuery {
            countLabel.stringValue = ""
            countLabel.textColor = .secondaryLabelColor
        } else if count == 0 {
            countLabel.stringValue = "Not found"
            countLabel.textColor = .systemRed
        } else if index >= 0 {
            countLabel.stringValue = "\(index + 1) of \(count)\(capped ? "+" : "")"
            countLabel.textColor = .secondaryLabelColor
        } else {
            countLabel.stringValue = "\(count)\(capped ? "+" : "") matches"
            countLabel.textColor = .secondaryLabelColor
        }
        steps.setEnabled(count > 0, forSegment: 0)
        steps.setEnabled(count > 0, forSegment: 1)
    }

    // MARK: Actions

    @objc private func fieldAction(_ sender: Any?) { onQueryChange?() }
    @objc private func matchCaseChanged(_ sender: Any?) { onQueryChange?() }
    @objc private func doneAction(_ sender: Any?) { onClose?() }
    @objc private func stepAction(_ sender: NSSegmentedControl) { onStep?(sender.selectedSegment == 1) }

    // MARK: NSSearchFieldDelegate

    func controlTextDidChange(_ obj: Notification) { onQueryChange?() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onStep?(!(NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false))
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onClose?()
            return true
        default:
            return false
        }
    }
}
