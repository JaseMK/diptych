// PHASE 0 STUB — replaced by workstream B. Keep the public surface (PLAN.md §3.5).
import AppKit
import DiptychCore

@MainActor
final class EditorController: NSObject, EditorScrolling, NSTextViewDelegate {
    /// Set by WindowModel. Report user-driven scrolls only.
    weak var sync: PaneSyncing?
    /// Called on every user edit with the full new text.
    var onTextChange: ((String) -> Void)?

    /// The view to place in the split (an NSScrollView containing the text view).
    let view: NSScrollView
    private let textView: NSTextView

    override init() {
        view = NSTextView.scrollableTextView()
        textView = view.documentView as! NSTextView
        super.init()
        textView.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        textView.allowsUndo = true
        textView.delegate = self
    }

    var text: String { textView.string }

    /// Replace the text from outside (open, revert). No-op if unchanged.
    func setText(_ newText: String) {
        guard newText != textView.string else { return }
        textView.string = newText
    }

    func setFontSize(_ size: CGFloat) {
        textView.font = .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func setSpellChecking(_ enabled: Bool) {
        textView.isContinuousSpellCheckingEnabled = enabled
    }

    /// The fractional source line currently at the top of the visible area.
    func currentTopPosition() -> SourcePosition { .top }

    func scroll(to position: SourcePosition) {}

    func focus() { textView.window?.makeFirstResponder(textView) }

    func textDidChange(_ notification: Notification) {
        onTextChange?(textView.string)
    }
}
