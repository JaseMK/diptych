import Foundation
import Testing
@testable import DiptychCore

/// `‸` marks the cursor; returns the edited text with `‸` at the new cursor, or nil when no edit.
private func tab(_ marked: String, outdent: Bool = false) -> String? {
    let ns = marked as NSString
    let r = ns.range(of: "‸")
    let text = ns.replacingCharacters(in: r, with: "")
    guard let edit = ListIndent.edit(in: text, selection: NSRange(location: r.location, length: 0), outdent: outdent) else { return nil }
    let out = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement) as NSString
    return out.substring(to: edit.selection.location) + "‸" + out.substring(from: edit.selection.location)
}

@Test func listItemDetection() {
    for line in ["- a", "* a", "+ a", "1. a", "10) a", "  - a", "\t- a", "-", "- ", "- [ ] t", "1."] {
        #expect(ListIndent.isListItem(line), "\(line)")
    }
    for line in ["", "text", "-a", "1.a", "--- ", "***", "- - -", "* * *", "# h", "> - a", "1234567890. a", "a - b"] {
        #expect(!ListIndent.isListItem(line), "\(line)")
    }
}

@Test func tabIndentsTheWholeItemAndKeepsTheCursor() {
    #expect(tab("- it‸em") == "    - it‸em")
    #expect(tab("- item‸") == "    - item‸")
    #expect(tab("1. one\n- tw‸o\n- three") == "1. one\n    - tw‸o\n- three")
}

@Test func tabAtTheStartOfTheLineKeepsTheCursorBeforeTheMarker() {
    #expect(tab("‸- item") == "    ‸- item")
}

@Test func shiftTabOutdents() {
    #expect(tab("    - it‸em", outdent: true) == "- it‸em")
    #expect(tab("      - it‸em", outdent: true) == "  - it‸em")
    #expect(tab("  - it‸em", outdent: true) == "- it‸em")
    #expect(tab("\t- it‸em", outdent: true) == "- it‸em")
}

@Test func shiftTabAtTopLevelDoesNothing() {
    #expect(tab("- it‸em", outdent: true) == nil)
}

@Test func shiftTabWithTheCursorInsideTheRemovedIndent() {
    #expect(tab("  ‸  - item", outdent: true) == "‸- item")
    #expect(tab("‸    - item", outdent: true) == "‸- item")
}

@Test func nestedItemsMoveWithTheirParent() {
    let text = "- a\n- b‸\n    - b1\n        - b2\n\n    continued\n- c"
    #expect(tab(text) == "- a\n    - b‸\n        - b1\n            - b2\n\n        continued\n- c")
    let outdent = "- a\n    - b‸\n        - b1\n            - b2\n- c"
    #expect(tab(outdent, outdent: true) == "- a\n- b‸\n    - b1\n        - b2\n- c")
}

@Test func blankLinesAfterTheItemAreNotTouched() {
    #expect(tab("- a‸\n\n- b") == "    - a‸\n\n- b")
}

@Test func outdentRemovesOnlyAsMuchAsTheItemHad() {
    // The item has two spaces: its children lose two as well, not four.
    #expect(tab("  - a‸\n      - b", outdent: true) == "- a‸\n    - b")
}

@Test func numberedAndTaskItems() {
    #expect(tab("2. second‸") == "    2. second‸")
    #expect(tab("- [ ] todo‸") == "    - [ ] todo‸")
}

@Test func tabOnTabIndentedItemAddsATab() {
    #expect(tab("\t- a‸") == "\t\t- a‸")
}

@Test func nonListLinesAreLeftAlone() {
    #expect(tab("plain‸ text") == nil)
    #expect(tab("‸") == nil)
    #expect(tab("---‸") == nil)
}

@Test func selectionWithinTheLineIsMapped() {
    let text = "- some text"
    let edit = ListIndent.edit(in: text, selection: NSRange(location: 2, length: 4), outdent: false)
    #expect(edit?.selection == NSRange(location: 6, length: 4))
    let back = ListIndent.edit(in: "    - some text", selection: NSRange(location: 6, length: 4), outdent: true)
    #expect(back?.selection == NSRange(location: 2, length: 4))
}

@Test func multiLineSelectionIsNotHandled() {
    #expect(ListIndent.edit(in: "- a\n- b", selection: NSRange(location: 0, length: 7), outdent: false) == nil)
}

@Test func crlfDocuments() {
    let text = "- a\r\n    - b\r\n- c"
    let edit = ListIndent.edit(in: text, selection: NSRange(location: 2, length: 0), outdent: false)
    let out = (text as NSString).replacingCharacters(in: edit!.range, with: edit!.replacement)
    #expect(out == "    - a\r\n        - b\r\n- c")
}
