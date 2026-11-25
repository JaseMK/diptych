import Foundation
import Testing
@testable import DiptychCore

/// `‸` marks the cursor and `‹…›` a selection in the text; the result is the new text marked the same way.
private func parse(_ marked: String) -> (String, NSRange) {
    let ns = marked as NSString
    let open = ns.range(of: "‹")
    if open.location != NSNotFound {
        let close = ns.range(of: "›")
        let text = marked.replacingOccurrences(of: "‹", with: "").replacingOccurrences(of: "›", with: "")
        return (text, NSRange(location: open.location, length: close.location - open.location - 1))
    }
    let c = ns.range(of: "‸")
    return (ns.replacingCharacters(in: c, with: ""), NSRange(location: c.location, length: 0))
}

private func mark(_ text: String, _ sel: NSRange) -> String {
    let ns = text as NSString
    if sel.length == 0 { return ns.substring(to: sel.location) + "‸" + ns.substring(from: sel.location) }
    return ns.substring(to: sel.location) + "‹" + ns.substring(with: sel) + "›" + ns.substring(from: NSMaxRange(sel))
}

private func render(_ text: String, _ action: TableNavigation.Action?) -> String? {
    switch action {
    case nil: return nil
    case .select(let r)?: return mark(text, r)
    case .edit(let e)?: return mark((text as NSString).replacingCharacters(in: e.range, with: e.replacement), e.selection)
    }
}

private func tab(_ marked: String, back: Bool = false) -> String? {
    let (text, sel) = parse(marked)
    return render(text, TableNavigation.tab(in: text, selection: sel, backward: back))
}

private func enter(_ marked: String) -> String? {
    let (text, sel) = parse(marked)
    return render(text, TableNavigation.returnKey(in: text, selection: sel))
}

// MARK: Tab

@Test func tabSelectsTheNextCellsText() {
    #expect(tab("| ‸Name  | Qty |\n| ----- | --- |\n| Apple | 3   |")
             == "| Name  | ‹Qty› |\n| ----- | --- |\n| Apple | 3   |")
}

@Test func tabWithinARowMovesRightAndSelectsContent() {
    let out = tab("| Name  | Qty |\n| ----- | --- |\n| Ap‸ple | 3   |")
    #expect(out == "| Name  | Qty |\n| ----- | --- |\n| Apple | ‹3›   |")
}

@Test func tabFromTheLastCellGoesToTheNextRowSkippingTheDelimiter() {
    let out = tab("| Name  | Qty‸ |\n| ----- | --- |\n| Apple | 3   |")
    #expect(out == "| Name  | Qty |\n| ----- | --- |\n| ‹Apple› | 3   |")
}

@Test func tabFromTheLastBodyRowAddsARow() {
    let out = tab("| Name  | Qty |\n| ----- | --- |\n| Apple | 3   |\n| Pear  | ‸12  |")
    #expect(out == "| Name  | Qty |\n| ----- | --- |\n| Apple | 3   |\n| Pear  | 12  |\n| ‸      |     |")
}

@Test func tabAddsARowToATableWithoutBody() {
    let out = tab("| A | B‸ |\n|---|---|")
    #expect(out == "| A   | B   |\n| --- | --- |\n| ‸    |     |")
}

@Test func tabFromTheDelimiterRowGoesToTheFirstBodyCell() {
    #expect(tab("| Name  | Qty |\n| --‸--- | --- |\n| Apple | 3   |") == "| Name  | Qty |\n| ----- | --- |\n| ‹Apple› | 3   |")
}

@Test func tabTidiesTheTableAsItGoes() {
    let out = tab("| Name | Qty |\n|---|---|\n| ‸Watermelon | 3 |")
    #expect(out == "| Name       | Qty |\n| ---------- | --- |\n| Watermelon | ‹3›   |")
}

@Test func tabOnAnEmptyCellPutsTheCursorInsideIt() {
    let out = tab("| A | B |\n| --- | --- |\n| ‸x |  |")
    #expect(out == "| A   | B   |\n| --- | --- |\n| x   | ‸    |")
}

// MARK: Shift-Tab

@Test func backtabMovesToThePreviousCell() {
    #expect(tab("| Name  | Qty |\n| ----- | --- |\n| Apple | ‸3   |", back: true)
             == "| Name  | Qty |\n| ----- | --- |\n| ‹Apple› | 3   |")
}

@Test func backtabFromTheFirstCellGoesToTheLastCellOfThePreviousRow() {
    #expect(tab("| Name  | Qty |\n| ----- | --- |\n| ‸Apple | 3   |\n| Pear  | 12  |", back: true)
             == "| Name  | ‹Qty› |\n| ----- | --- |\n| Apple | 3   |\n| Pear  | 12  |")
}

@Test func backtabStopsAtTheFirstHeaderCell() {
    #expect(tab("| ‸Name  | Qty |\n| ----- | --- |\n| Apple | 3   |", back: true)
             == "| ‹Name›  | Qty |\n| ----- | --- |\n| Apple | 3   |")
}

@Test func tabAndBacktabRoundTripThroughACell() {
    var text = "| ‸Name  | Qty |\n| ----- | --- |\n| Apple | 3   |\n| Pear  | 12  |"
    var visited: [String] = []
    for _ in 0..<5 {
        let (t, s) = parse(text)
        guard case .select(let r)? = TableNavigation.tab(in: t, selection: s, backward: false) else { Issue.record("expected a move"); return }
        visited.append((t as NSString).substring(with: r))
        text = mark(t, r)
    }
    #expect(visited == ["Qty", "Apple", "3", "Pear", "12"])
    // The sixth Tab, from the last cell of the last row, adds a row.
    let (t, s) = parse(text)
    guard case .edit? = TableNavigation.tab(in: t, selection: s, backward: false) else { Issue.record("expected a new row"); return }
}

// MARK: Return

@Test func returnInABodyRowAddsARowBelowAndMovesIntoIt() {
    let out = enter("| Name  | Qty |\n| ----- | --- |\n| App‸le | 3   |\n| Pear  | 12  |")
    #expect(out == "| Name  | Qty |\n| ----- | --- |\n| Apple | 3   |\n| ‸      |     |\n| Pear  | 12  |")
}

@Test func returnInTheLastRowAppendsARow() {
    let out = enter("| Name  | Qty |\n| ----- | --- |\n| Apple | 3   |\n| Pear  | 12‸  |")
    #expect(out == "| Name  | Qty |\n| ----- | --- |\n| Apple | 3   |\n| Pear  | 12  |\n| ‸      |     |")
}

@Test func returnOnAnEmptyLastRowLeavesTheTable() {
    let out = enter("| Name  | Qty |\n| ----- | --- |\n| Apple | 3   |\n| ‸      |     |")
    #expect(out == "| Name  | Qty |\n| ----- | --- |\n| Apple | 3   |\n‸")
}

@Test func returnOnAnEmptyRowInTheMiddleAddsAnotherRow() {
    let out = enter("| A   | B   |\n| --- | --- |\n| ‸    |     |\n| x   | y   |")
    #expect(out == "| A   | B   |\n| --- | --- |\n|     |     |\n| ‸    |     |\n| x   | y   |")
}

@Test func returnInTheHeaderGoesToTheFirstBodyRow() {
    let out = enter("| Na‸me  | Qty |\n| ----- | --- |\n| Apple | 3   |")
    #expect(out == "| Name  | Qty |\n| ----- | --- |\n| ‹Apple› | 3   |")
}

@Test func returnInTheHeaderOfABodylessTableAddsARow() {
    #expect(enter("| A‸ | B |\n|---|---|") == "| A   | B   |\n| --- | --- |\n| ‸    |     |")
}

@Test func returnWithASelectionInsideTheRowActsLikeReturnAtItsEnd() {
    let out = enter("| Name  | Qty |\n| ----- | --- |\n| ‹Apple› | 3   |")
    #expect(out == "| Name  | Qty |\n| ----- | --- |\n| Apple | 3   |\n| ‸      |     |")
}

// MARK: Not handled

@Test func linesOutsideTablesAreNotHandled() {
    #expect(tab("plain ‸text") == nil)
    #expect(enter("plain ‸text") == nil)
    #expect(tab("a | b‸\nno delimiter here") == nil)
    #expect(tab("- item | with pipe‸") == nil)
}

@Test func lineAboveTheHeaderIsNotInTheTable() {
    #expect(tab("intro‸\n\n| A | B |\n|---|---|\n| 1 | 2 |") == nil)
}

@Test func selectionSpanningLinesIsNotHandled() {
    let text = "| A | B |\n|---|---|\n| 1 | 2 |"
    #expect(TableNavigation.tab(in: text, selection: NSRange(location: 2, length: 12), backward: false) == nil)
    #expect(TableNavigation.returnKey(in: text, selection: NSRange(location: 2, length: 12)) == nil)
}

@Test func tablesInFencedCodeAreNotHandled() {
    #expect(tab("```\n| A | B‸ |\n|---|---|\n```") == nil)
}

@Test func tablesInBlockQuotesAreNotHandled() {
    #expect(tab("> | A | B‸ |\n> |---|---|") == nil)
}

// MARK: Escapes and details

@Test func escapedPipesAreCellContent() {
    let out = tab("| A | B |\n| --- | --- |\n| ‸a\\|b | c |")
    #expect(out == "| A    | B   |\n| ---- | --- |\n| a\\|b | ‹c›   |")
}

@Test func crlfTablesKeepTheirLineEndings() {
    let text = "| A | B |\r\n| --- | --- |\r\n| 1 | 2‸ |"
    let (t, s) = parse(text)
    guard case .edit(let e)? = TableNavigation.tab(in: t, selection: s, backward: false) else { Issue.record("expected an edit"); return }
    let out = (t as NSString).replacingCharacters(in: e.range, with: e.replacement)
    #expect(out == "| A   | B   |\r\n| --- | --- |\r\n| 1   | 2   |\r\n|     |     |")
    #expect(e.selection == NSRange(location: (out as NSString).range(of: "|     |     |").location + 2, length: 0))
}

@Test func tidyTableNeedsNoEditWhenAlreadyTidy() {
    let (t, s) = parse("| Name  | ‸Qty |\n| ----- | --- |\n| Apple | 3   |")
    guard case .select? = TableNavigation.tab(in: t, selection: s, backward: false) else {
        Issue.record("a tidy table should only move the selection")
        return
    }
}

@Test func indentedTableKeepsItsIndent() {
    let out = tab("  | A | B |\n  |---|---|\n  | ‸1 | 2 |")
    #expect(out == "  | A   | B   |\n  | --- | --- |\n  | 1   | ‹2›   |")
}

@Test func wideCharactersKeepColumnsAligned() {
    let out = tab("| 名前 | B |\n|---|---|\n| ‸x | y |")
    #expect(out == "| 名前 | B   |\n| ---- | --- |\n| x    | ‹y›   |")
}

// MARK: - Fixes from review

@Test func returnAtTheStartOfARowIsLeftToTheEditor() {
    #expect(enter("‸| a | b |\n|---|---|\n| 1 | 2 |\n") == nil)
    #expect(enter("| a | b |\n|---|---|\n  ‸| 1 | 2 |\n") == nil)
}

@Test func aListItemWithAPipeAfterATableIsNotARow() {
    let table = "| a | b |\n|---|---|\n| 1 | 2 |\n"
    #expect(enter(table + "- item | x‸") == nil)
    #expect(tab(table + "- item | x‸") == nil)
    #expect(enter(table + "1. item | x‸") == nil)
    #expect(enter(table + "## heading | x‸") == nil)
}

@Test func aDelimiterRowWithoutOuterPipesStillCounts() {
    #expect(enter("a | b\n--- | ---\n1 | 2‸") != nil)
}
