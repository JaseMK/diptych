import AppKit
import DiptychCore

// v1.1 editor surface (PLAN.md §8.2). Phase 0 stubs; Workstream E implements them.
// Signatures are frozen: Workstream M calls them from menus and the window model.
extension EditorController {
    /// ⌘K. Wraps the selection as `[text](url)`, using a URL on the pasteboard when there is one.
    func insertLink() {}

    /// ⌥⌘1–6 sets the heading level of every selected line; 0 (⌥⌘0) makes them plain paragraphs.
    func setHeading(level: Int) {}

    /// Re-aligns the columns of the Markdown table around the cursor. Returns false (and beeps)
    /// when the cursor is not in a table.
    @discardableResult
    func tidyTable() -> Bool { NSSound.beep(); return false }

    /// Puts the cursor at the start of a 0-based source line and scrolls it to the top.
    func goToLine(_ line: Int) {}

    /// The current selection (UTF-16).
    var selectedRange: NSRange { NSRange(location: 0, length: 0) }

    /// The selected text, or "" when nothing is selected.
    var selectedText: String { "" }
}
