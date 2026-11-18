import AppKit
import DiptychCore

// v1.1 editor surface (PLAN.md §8.2). Workstream M calls these from menus and the window model.
// All edits are single undo steps and do nothing (beyond a beep) in a read-only document.
extension EditorController {
    /// ⌘K. Wraps the selection as `[text](url)`, using a URL on the pasteboard when there is one.
    func insertLink() {
        textView.insertLinkAtSelection()
    }

    /// ⌥⌘1–6 sets the heading level of every selected line; 0 (⌥⌘0) makes them plain paragraphs.
    func setHeading(level: Int) {
        textView.setHeading(level: level)
    }

    /// Re-aligns the columns of the Markdown table around the cursor. Returns false (and beeps)
    /// when the cursor is not in a table.
    @discardableResult
    func tidyTable() -> Bool {
        textView.tidyTableAroundCursor()
    }

    /// Puts the cursor at the start of a 0-based source line and scrolls it to the top. Does not report
    /// the scroll to `sync` (programmatic scroll) and does not move keyboard focus.
    func goToLine(_ line: Int) {
        let index = analysis().lineIndex
        let target = min(max(line, 0), index.lineCount - 1)
        textView.setSelectedRange(NSRange(location: index.lineStarts[target], length: 0))
        scroll(to: SourcePosition(line: Double(target)))
    }

    /// The current selection (UTF-16).
    var selectedRange: NSRange { textView.selectedRange() }

    /// The selected text, or "" when nothing is selected.
    var selectedText: String {
        let range = textView.selectedRange()
        guard range.length > 0 else { return "" }
        return (textView.string as NSString).substring(with: range)
    }
}
