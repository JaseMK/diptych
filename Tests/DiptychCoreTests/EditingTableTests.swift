import Foundation
import Testing
@testable import DiptychCore

/// Tidies the table at the `|`-less `text`, with the cursor at `cursor`; returns the new text and the
/// text with `‸` at the new cursor.
private func tidy(_ text: String, cursor: Int) -> (text: String, marked: String)? {
    guard let edit = TableFormatter.tidy(text: text, cursor: cursor) else { return nil }
    let out = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    let ns = out as NSString
    return (out, ns.substring(to: edit.selection.location) + "‸" + ns.substring(from: edit.selection.location))
}

/// `‸` marks the cursor in `marked`.
private func tidyMarked(_ marked: String) -> (text: String, marked: String)? {
    let ns = marked as NSString
    let r = ns.range(of: "‸")
    let text = ns.replacingCharacters(in: r, with: "")
    return tidy(text, cursor: r.location)
}

@Test func tidyAlignsColumns() {
    let text = """
    | Name | Qty |
    |---|---|
    | Apple | 3 |
    | Watermelon | 12 |
    """
    let expected = """
    | Name       | Qty |
    | ---------- | --- |
    | Apple      | 3   |
    | Watermelon | 12  |
    """
    #expect(tidy(text, cursor: 3)?.text == expected)
    #expect(tidy(text, cursor: text.utf16.count)?.text == expected)
}

@Test func tidyPreservesAlignmentMarkers() {
    let text = """
    | L | C | R | N |
    |:--|:-:|--:|---|
    | a | b | c | d |
    | long left | long centre | long right | long none |
    """
    let expected = """
    | L         |      C      |          R | N         |
    | :-------- | :---------: | ---------: | --------- |
    | a         |      b      |          c | d         |
    | long left | long centre | long right | long none |
    """
    #expect(tidy(text, cursor: 0)?.text == expected)
}

@Test func tidyEnforcesMinimumColumnWidthAndKeepsCentreMarkers() {
    let text = "|a|b|\n|:-:|:-|\n|1|2|"
    #expect(tidy(text, cursor: 1)?.text == "|  a  | b   |\n| :-: | :-- |\n|  1  | 2   |")
}

@Test func tidyAddsMissingLeadingAndTrailingPipes() {
    let text = "a | b\n--|--\n1 | 2"
    #expect(tidy(text, cursor: 0)?.text == "| a   | b   |\n| --- | --- |\n| 1   | 2   |")
}

@Test func tidyPadsShortRowsAndWidensForLongOnes() {
    let short = "| a | b | c |\n|---|---|---|\n| 1 |\n"
    #expect(tidy(short, cursor: 0)?.text == "| a   | b   | c   |\n| --- | --- | --- |\n| 1   |     |     |\n")
    let long = "| a | b |\n|---|---|\n| 1 | 2 | 3 |"
    #expect(tidy(long, cursor: 0)?.text == "| a   | b   |     |\n| --- | --- | --- |\n| 1   | 2   | 3   |")
}

@Test func tidyRespectsEscapedPipes() {
    let text = "| a | b |\n|---|---|\n| x \\| y | z |"
    let out = tidy(text, cursor: 0)?.text
    #expect(out == "| a      | b   |\n| ------ | --- |\n| x \\| y | z   |")
}

@Test func tidySplitsPipesInCodeSpansLikeGFM() {
    // GFM: only an escaped pipe stays inside a cell, even within backticks.
    let text = "| cmd | note |\n|---|---|\n| `a\\|b` | ok |"
    let out = tidy(text, cursor: 0)?.text
    #expect(out == "| cmd    | note |\n| ------ | ---- |\n| `a\\|b` | ok   |")
    #expect(TableFormatter.separators(in: Array("| `a|b` |".utf16)).count == 3)
}

@Test func tidyCountsWideCharactersAsTwoColumns() {
    #expect(TableFormatter.displayWidth("abc") == 3)
    #expect(TableFormatter.displayWidth("日本語") == 6)
    #expect(TableFormatter.displayWidth("한국") == 4)
    #expect(TableFormatter.displayWidth("é") == 1)
    #expect(TableFormatter.displayWidth("e\u{301}") == 1)       // combining accent
    #expect(TableFormatter.displayWidth("😀") == 2)
    #expect(TableFormatter.displayWidth("ＡＢ") == 4)           // full-width Latin
    let text = "| 名前 | n |\n|---|---|\n| 太郎 | 1 |\n| abcdef | 2 |"
    #expect(tidy(text, cursor: 0)?.text == "| 名前   | n   |\n| ------ | --- |\n| 太郎   | 1   |\n| abcdef | 2   |")
}

@Test func tidyIsIdempotent() {
    let text = "| a | bb |\n|:-:|--:|\n| ccc | d |"
    let once = tidy(text, cursor: 0)!.text
    #expect(tidy(once, cursor: 0)?.text == once)
}

@Test func tidyKeepsSurroundingText() {
    let text = "Intro paragraph\n\n| a | b |\n|-|-|\n| 1 | 2 |\n\nOutro | with a pipe\n"
    let out = tidy(text, cursor: 25)?.text
    #expect(out == "Intro paragraph\n\n| a   | b   |\n| --- | --- |\n| 1   | 2   |\n\nOutro | with a pipe\n")
}

@Test func tidyPreservesCRLF() {
    let text = "| a | b |\r\n|-|-|\r\n| 1 | 2 |\r\n"
    #expect(tidy(text, cursor: 0)?.text == "| a   | b   |\r\n| --- | --- |\r\n| 1   | 2   |\r\n")
}

@Test func tidyKeepsLeadingIndentation() {
    #expect(tidy("  | a | b |\n  |-|-|\n  | 1 | 2 |", cursor: 3)?.text == "  | a   | b   |\n  | --- | --- |\n  | 1   | 2   |")
}

@Test func tidyReturnsNilOutsideTables() {
    #expect(tidy("just text\n\nmore", cursor: 3) == nil)
    #expect(tidy("", cursor: 0) == nil)
    // a header with no delimiter row
    #expect(tidy("| a | b |\n| 1 | 2 |", cursor: 0) == nil)
    // delimiter cell count differs from the header
    #expect(tidy("| a | b |\n|---|\n| 1 | 2 |", cursor: 0) == nil)
    // blank line right below a table
    #expect(tidy("| a |\n|---|\n\nplain", cursor: 15) == nil)
    // cursor above the header
    #expect(tidy("a | b with pipe\n| c | d |\n|---|---|\n", cursor: 0) == nil)
    // block quotes are not handled
    #expect(tidy("> | a | b |\n> |---|---|\n", cursor: 2) == nil)
}

@Test func tidyIgnoresTablesInFencedCode() {
    let text = "```\n| a | b |\n|-|-|\n| 1 | 2 |\n```"
    #expect(tidy(text, cursor: 6) == nil)
}

@Test func tidyKeepsTheCursorInTheSameCell() {
    // cursor after "Wat" in the third row's first cell
    let r = tidyMarked("| Name | Qty |\n|---|---|\n| Apple | 3 |\n| Wat‸ermelon | 12 |")
    #expect(r?.marked == "| Name       | Qty |\n| ---------- | --- |\n| Apple      | 3   |\n| Wat‸ermelon | 12  |")
}

@Test func tidyCursorFollowsTheCellWhenColumnsMove() {
    let r = tidyMarked("|a|b|\n|-|-|\n|1|2‸|")
    #expect(r?.marked == "| a   | b   |\n| --- | --- |\n| 1   | 2‸   |")
    let h = tidyMarked("|a‸|bbbbb|\n|-|-|\n|1|2|")
    #expect(h?.marked == "| a‸   | bbbbb |\n| --- | ----- |\n| 1   | 2     |")
}

@Test func tidyCursorInRightAlignedAndCentredCells() {
    let r = tidyMarked("| h | wide header |\n|--:|:-:|\n| 1 | 2‸ |")
    #expect(r?.marked == "|   h | wide header |\n| --: | :---------: |\n|   1 |      2‸      |")
}

@Test func tidyCursorInLeadingWhitespaceOrOutsidePipes() {
    let a = tidyMarked("‸| a | b |\n|-|-|\n| 1 | 2 |")
    #expect(a?.marked == "| ‸a   | b   |\n| --- | --- |\n| 1   | 2   |")
    let b = tidyMarked("| a | b |‸\n|-|-|\n| 1 | 2 |")
    #expect(b?.marked == "| a   | b‸   |\n| --- | --- |\n| 1   | 2   |")
}

@Test func tidyCursorOnTheDelimiterRow() {
    let r = tidyMarked("| a | b |\n|-‸|-|\n| 1 | 2 |")
    #expect(r?.marked == "| a   | b   |\n| -‸-- | --- |\n| 1   | 2   |")
}

@Test func tidyAlreadyTidyTableStillReportsTheCursor() {
    let text = "| a   | b   |\n| --- | --- |\n| 1   | 2   |"
    let edit = TableFormatter.tidy(text: text, cursor: 2)
    #expect(edit?.replacement == text)
    #expect(edit?.selection == NSRange(location: 2, length: 0))
}
