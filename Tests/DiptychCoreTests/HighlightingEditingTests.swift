import Foundation
import Testing
@testable import DiptychCore

// MARK: - Return key

@Test func returnContinuesBullets() {
    #expect(ListContinuation.action(forLine: "- item", cursor: 6) == .insert("\n- "))
    #expect(ListContinuation.action(forLine: "  * item", cursor: 8) == .insert("\n  * "))
    #expect(ListContinuation.action(forLine: "+ item", cursor: 3) == .insert("\n+ "))  // mid-line split
}

@Test func returnIncrementsNumbers() {
    #expect(ListContinuation.action(forLine: "9. nine", cursor: 7) == .insert("\n10. "))
    #expect(ListContinuation.action(forLine: "1) one", cursor: 6) == .insert("\n2) "))
}

@Test func returnContinuesTasksAsUnchecked() {
    #expect(ListContinuation.action(forLine: "- [x] done", cursor: 10) == .insert("\n- [ ] "))
    #expect(ListContinuation.action(forLine: "- [ ] todo", cursor: 10) == .insert("\n- [ ] "))
}

@Test func returnContinuesBlockquotes() {
    #expect(ListContinuation.action(forLine: "> quote", cursor: 7) == .insert("\n> "))
    #expect(ListContinuation.action(forLine: "> > nested", cursor: 10) == .insert("\n> > "))
    #expect(ListContinuation.action(forLine: "> - item", cursor: 8) == .insert("\n> - "))
}

@Test func shiftReturnBreaksLineInsideItem() {
    #expect(SoftBreak.insertion(forLine: "- item") == "\n  ")
    #expect(SoftBreak.insertion(forLine: "    - nested") == "\n      ")
    #expect(SoftBreak.insertion(forLine: "10. ten") == "\n    ")
    #expect(SoftBreak.insertion(forLine: "- [ ] task") == "\n  ")
    #expect(SoftBreak.insertion(forLine: "> - quoted") == "\n>   ")
    #expect(SoftBreak.insertion(forLine: "> quote") == "\n> ")
    #expect(SoftBreak.insertion(forLine: "  plain") == "\n  ")
    #expect(SoftBreak.insertion(forLine: "plain") == "\n")
}

@Test func shiftReturnAddsHardBreak() {
    #expect(SoftBreak.hardBreak(forLineBeforeCursor: "- item") == "\\\n  ")
    #expect(SoftBreak.hardBreak(forLineBeforeCursor: "- item\\") == "\n  ")
    #expect(SoftBreak.hardBreak(forLineBeforeCursor: "- ") == "\n  ")
    #expect(SoftBreak.hardBreak(forLineBeforeCursor: "plain text") == "\\\n")
    #expect(SoftBreak.hardBreak(forLineBeforeCursor: "") == "\n")
}

@Test func continuationLineFindsItsItem() {
    #expect(SoftBreak.owningItem(ofContinuation: "  second line", previousLines: ["- first\\"]) == "- first\\")
    #expect(SoftBreak.owningItem(ofContinuation: "   more", previousLines: ["   line two", "3. three"]) == "3. three")
    #expect(SoftBreak.owningItem(ofContinuation: "  text", previousLines: ["", "- item"]) == nil)
    #expect(SoftBreak.owningItem(ofContinuation: "  code", previousLines: ["paragraph"]) == nil)
    #expect(SoftBreak.owningItem(ofContinuation: "- own marker", previousLines: ["- item"]) == nil)
}

@Test func returnOnEmptyItemEndsList() {
    // Top level: the list ends with a blank line after it.
    #expect(ListContinuation.action(forLine: "- ", cursor: 2) == .endList(length: 2, replacement: "\n"))
    #expect(ListContinuation.action(forLine: "- [ ] ", cursor: 6) == .endList(length: 6, replacement: "\n"))
    // Nested: the empty item moves out one level.
    #expect(ListContinuation.action(forLine: "  3. ", cursor: 5) == .endList(length: 5, replacement: "3. "))
    #expect(ListContinuation.action(forLine: "        - ", cursor: 10) == .endList(length: 10, replacement: "    - "))
    #expect(ListContinuation.action(forLine: "\t- [ ] ", cursor: 7) == .endList(length: 7, replacement: "- [ ] "))
    #expect(ListContinuation.action(forLine: "> ", cursor: 2) == .endList(length: 2, replacement: ""))
    #expect(ListContinuation.action(forLine: "> - ", cursor: 4) == .endList(length: 4, replacement: "> "))
}

@Test func returnInsideThePrefixIsPlain() {
    #expect(ListContinuation.action(forLine: "- item", cursor: 1) == .none)
    #expect(ListContinuation.action(forLine: "> q", cursor: 0) == .none)
}

@Test func returnKeepsIndentOnPlainLines() {
    #expect(ListContinuation.action(forLine: "    code", cursor: 8) == .insert("\n    "))
    #expect(ListContinuation.action(forLine: "plain", cursor: 5) == .none)
    #expect(ListContinuation.action(forLine: "**bold**", cursor: 8) == .none)
    #expect(ListContinuation.action(forLine: "-notalist", cursor: 9) == .none)
}

// MARK: - Bold / italic

private func apply(_ edit: TextEdit, to text: String) -> (String, NSRange) {
    let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    return (result, edit.selection)
}

private func toggled(_ marker: String, _ text: String, _ sel: NSRange) -> (String, String) {
    let (out, newSel) = apply(EmphasisToggle.edit(marker: marker, in: text, selection: sel), to: text)
    return (out, (out as NSString).substring(with: newSel))
}

@Test func boldWrapsSelection() {
    let (out, sel) = toggled("**", "make bold now", NSRange(location: 5, length: 4))
    #expect(out == "make **bold** now")
    #expect(sel == "bold")
}

@Test func italicWrapsSelection() {
    let (out, sel) = toggled("*", "an idea", NSRange(location: 3, length: 4))
    #expect(out == "an *idea*")
    #expect(sel == "idea")
}

@Test func boldTogglesOffWhenSurrounded() {
    let (out, sel) = toggled("**", "make **bold** now", NSRange(location: 7, length: 4))
    #expect(out == "make bold now")
    #expect(sel == "bold")
}

@Test func boldTogglesOffWhenSelectionIncludesMarkers() {
    let (out, sel) = toggled("**", "make **bold** now", NSRange(location: 5, length: 8))
    #expect(out == "make bold now")
    #expect(sel == "bold")
}

@Test func italicInsideBoldAddsItalicWithoutBreakingBold() {
    let (out, _) = toggled("*", "**bold**", NSRange(location: 2, length: 4))
    #expect(out == "***bold***")
    let (back, _) = toggled("*", "***bold***", NSRange(location: 3, length: 4))
    #expect(back == "**bold**")
    let (noBold, _) = toggled("**", "***bold***", NSRange(location: 3, length: 4))
    #expect(noBold == "*bold*")
}

@Test func toggleWithEmptySelectionInsertsPairAndPlacesCursorBetween() {
    let edit = EmphasisToggle.edit(marker: "**", in: "ab", selection: NSRange(location: 1, length: 0))
    #expect(edit.replacement == "****")
    #expect(edit.selection == NSRange(location: 3, length: 0))
    let (out, _) = apply(edit, to: "ab")
    #expect(out == "a****b")
    // And toggling again with the cursor between the pair removes it.
    let back = EmphasisToggle.edit(marker: "**", in: out, selection: NSRange(location: 3, length: 0))
    #expect(apply(back, to: out).0 == "ab")
}

@Test func toggleHandlesEmojiSelections() {
    let (out, sel) = toggled("*", "a 😀 b", NSRange(location: 2, length: 2))
    #expect(out == "a *😀* b")
    #expect(sel == "😀")
}
