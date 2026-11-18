import Foundation
import Testing
@testable import DiptychCore

/// Applies the edit. A `|` in `text` marks the cursor; a `[`…`]` pair marks a selection (use `«` and `»`).
private func run(_ level: Int, _ marked: String) -> String? {
    var text = ""
    var sel = NSRange(location: 0, length: 0)
    var open: Int? = nil
    for ch in marked {
        let here = text.utf16.count
        switch ch {
        case "«": open = here
        case "»": sel = NSRange(location: open ?? here, length: here - (open ?? here))
        case "|": sel = NSRange(location: here, length: 0)
        default: text.append(ch)
        }
    }
    guard let edit = HeadingEditing.setLevel(level, in: text, selection: sel) else { return nil }
    var out = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement) as String
    let ns = out as NSString
    if edit.selection.length == 0 {
        out = ns.substring(to: edit.selection.location) + "|" + ns.substring(from: edit.selection.location)
    } else {
        out = ns.substring(to: edit.selection.location) + "«" + ns.substring(with: edit.selection) + "»"
            + ns.substring(from: NSMaxRange(edit.selection))
    }
    return out
}

@Test func headingAddsMarkerToPlainLine() {
    #expect(run(2, "hel|lo") == "## hel|lo")
    #expect(run(1, "|hello") == "# |hello")
    #expect(run(6, "hello|") == "###### hello|")
}

@Test func headingReplacesExistingLevel() {
    #expect(run(3, "# Title|") == "### Title|")
    #expect(run(1, "###### De|ep") == "# De|ep")
    #expect(run(2, "#   spaced|") == "## spaced|")
}

@Test func headingSameLevelIsNoOp() {
    #expect(run(2, "## Same|") == nil)
}

@Test func paragraphRemovesTheMarker() {
    #expect(run(0, "## Title|") == "Title|")
    #expect(run(0, "|### Title") == "|Title")
    #expect(run(0, "plain|") == nil)
}

@Test func headingStripsClosingHashes() {
    #expect(run(1, "## Title ##|") == "# Title|")
    #expect(run(2, "## Title ##|") == "## Title|")
    #expect(run(0, "# Title #|") == "Title|")
}

@Test func headingKeepsHashesThatAreContent() {
    #expect(run(2, "# C#|") == "## C#|")
    #expect(run(1, "#hashtag|") == "# #hashtag|")
    #expect(run(1, "####### seven|") == "# ####### seven|")
}

@Test func headingDropsLeadingSpacesOfPlainLine() {
    #expect(run(2, "   hello|") == "## hello|")
    #expect(run(2, "  # hi|") == "## hi|")
}

@Test func headingOnBlankLineMakesEmptyHeading() {
    #expect(run(1, "|") == "# |")
    #expect(run(0, "|") == nil)
}

@Test func headingAppliesToEveryTouchedLine() {
    #expect(run(2, "«one\ntwo\n# three»\nfour") == "«## one\n## two\n## three»\nfour")
    // a selection that ends at the start of a line does not touch that line
    #expect(run(1, "«one\ntwo\n»three") == "«# one\n# two\n»three")
}

@Test func headingSkipsBlankLinesInAMultiLineSelection() {
    #expect(run(1, "«one\n\ntwo»") == "«# one\n\n# two»")
}

@Test func headingLeavesFencedCodeAlone() {
    #expect(run(1, "«```\n# comment\n```\ntext»") == "«```\n# comment\n```\n# text»")
    #expect(run(1, "```\n# comm|ent\n```") == nil)
    #expect(run(0, "---\ntitle: x\n---\n# H|") == "---\ntitle: x\n---\nH|")
}

@Test func headingKeepsLineTerminators() {
    let text = "a\r\nb\r\n"
    let edit = HeadingEditing.setLevel(2, in: text, selection: NSRange(location: 0, length: 4))
    #expect((text as NSString).replacingCharacters(in: edit!.range, with: edit!.replacement) == "## a\r\n## b\r\n")
}

@Test func headingSelectionInsideMarkerMovesToItsEnd() {
    #expect(run(1, "##| Title") == "# |Title")
    #expect(run(3, "«## Title»") == "«### Title»")
}

@Test func headingLevelIsClamped() {
    #expect(run(9, "x|") == "###### x|")
    #expect(run(-3, "## x|") == "x|")
}

@Test func levelOfLine() {
    #expect(HeadingEditing.level(ofLine: "### a") == 3)
    #expect(HeadingEditing.level(ofLine: "plain") == 0)
    #expect(HeadingEditing.level(ofLine: "#nospace") == 0)
}
