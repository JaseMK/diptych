import Foundation
import Testing
@testable import DiptychCore

/// Types `typed` into `marked` (one line; `‸` is the cursor, `‹…›` a selection) and returns the line with
/// the result marked the same way, or nil when the character is inserted as usual.
private func type(_ typed: String, _ marked: String, state: MarkdownLineState = .normal) -> String? {
    let (line, sel) = parse(marked)
    guard let action = AutoPair.action(typing: typed, line: line, selection: sel, lineState: state) else { return nil }
    switch action {
    case .moveCursor(let c):
        return mark(line, NSRange(location: c, length: 0))
    case .edit(let e):
        return mark((line as NSString).replacingCharacters(in: e.range, with: e.replacement), e.selection)
    }
}

/// Types one character the way the editor does: the auto-pair action if there is one, else a plain insert.
private func typeKey(_ typed: String, _ marked: String) -> String {
    if let out = type(typed, marked) { return out }
    let (line, sel) = parse(marked)
    return mark((line as NSString).replacingCharacters(in: sel, with: typed),
                NSRange(location: sel.location + typed.utf16.count, length: 0))
}

private func backspace(_ marked: String, state: MarkdownLineState = .normal) -> String? {
    let (line, sel) = parse(marked)
    guard let e = AutoPair.backspace(line: line, cursor: sel.location, lineState: state) else { return nil }
    return mark((line as NSString).replacingCharacters(in: e.range, with: e.replacement), e.selection)
}

private func parse(_ marked: String) -> (String, NSRange) {
    let ns = marked as NSString
    let open = ns.range(of: "‹")
    if open.location != NSNotFound {
        let close = ns.range(of: "›")
        let line = marked.replacingOccurrences(of: "‹", with: "").replacingOccurrences(of: "›", with: "")
        return (line, NSRange(location: open.location, length: close.location - open.location - 1))
    }
    let c = ns.range(of: "‸")
    return (ns.replacingCharacters(in: c, with: ""), NSRange(location: c.location, length: 0))
}

private func mark(_ line: String, _ sel: NSRange) -> String {
    let ns = line as NSString
    if sel.length == 0 { return ns.substring(to: sel.location) + "‸" + ns.substring(from: sel.location) }
    return ns.substring(to: sel.location) + "‹" + ns.substring(with: sel) + "›" + ns.substring(from: NSMaxRange(sel))
}

// MARK: Pairing

@Test func pairsOpenersAtTheEndOfALineAndBeforeSpaces() {
    #expect(type("(", "text ‸") == "text (‸)")
    #expect(type("[", "‸") == "[‸]")
    #expect(type("`", "run ‸") == "run `‸`")
    #expect(type("(", "a ‸ b") == "a (‸) b")
}

@Test func doesNotPairInsideAWord() {
    #expect(type("(", "fo‸o") == nil)
    #expect(type("[", "‸word") == nil)
    #expect(type("`", "‸word") == nil)
}

@Test func pairsBeforeClosingPunctuation() {
    #expect(type("(", "(a ‸)") == "(a (‸))")
    #expect(type("[", "see ‸.") == "see [‸].")
    #expect(type("(", "[a]‸,") == "[a](‸),")
}

@Test func quotesAsterisksAndUnderscoresAreNotPaired() {
    #expect(type("\"", "say ‸") == nil)
    #expect(type("'", "don‸") == nil)
    #expect(type("*", "‸") == nil)
    #expect(type("_", "word ‸") == nil)
    #expect(type("{", "‸") == nil)
}

@Test func escapedOpenerIsNotPaired() {
    #expect(type("(", "\\‸") == nil)
    #expect(type("`", "\\‸") == nil)
}

@Test func noPairingInsideFencesOrFrontMatter() {
    for state in [MarkdownLineState.fenceBody, .fenceOpen, .fenceClose, .frontMatter] {
        #expect(type("(", "‸", state: state) == nil)
        #expect(type("`", "‸", state: state) == nil)
    }
}

@Test func noPairingInsideInlineCode() {
    #expect(type("(", "`call ‸") == nil)
    #expect(type("[", "`a[0‸`") == nil)
    // After the span is closed, pairing resumes.
    #expect(type("(", "`a` ‸") == "`a` (‸)")
    // An escaped backtick does not open a span.
    #expect(type("(", "\\` ‸") == "\\` (‸)")
}

// MARK: Typing over a closer

@Test func typingTheCloserMovesOverIt() {
    #expect(type(")", "(a‸)") == "(a)‸")
    #expect(type("]", "[a‸]") == "[a]‸")
    #expect(type("]", "- [ ‸]") == "- [ ]‸")
    #expect(type(")", "f(a, (b)‸)") == "f(a, (b))‸")
}

@Test func closerWithoutAnUnmatchedOpenerIsInsertedAsUsual() {
    #expect(type(")", "a‸) b") == nil)
    #expect(type("]", "[x] ‸]") == nil)
}

@Test func typingALinkKeyByKeyEndsExact() {
    var line = "‸"
    for ch in "[text](url)" { line = typeKey(String(ch), line) }
    #expect(line == "[text](url)‸")
}

// MARK: Backticks and fences

@Test func typingBackticksForAFenceYieldsExactlyThree() {
    var line = "‸"
    for _ in 0..<3 { line = typeKey("`", line) }
    #expect(line == "```‸")
    // And a closing fence typed on its own line.
    var close = "‸"
    for _ in 0..<3 { close = typeKey("`", close) }
    #expect(close == "```‸")
}

@Test func codeSpanOpensAndClosesWithoutExtraBackticks() {
    #expect(type("`", "‸") == "`‸`")
    #expect(type("`", "`code‸`") == "`code`‸")
    var line = "‸"
    for ch in "`code`" { line = typeKey(String(ch), line) }
    #expect(line == "`code`‸")
    // Closing a span that was typed without a partner just inserts.
    #expect(type("`", "x `code‸") == nil)
}

@Test func backtickBeforeAnExistingSpanIsNotSkipped() {
    #expect(type("`", "`a` ‸`b`") == nil)
}

// MARK: Backspace

@Test func backspaceDeletesAnEmptyPair() {
    #expect(backspace("(‸)") == "‸")
    #expect(backspace("a [‸] b") == "a ‸ b")
    #expect(backspace("x `‸`") == "x ‸")
}

@Test func backspaceElsewhereIsUntouched() {
    #expect(backspace("(a‸)") == nil)
    #expect(backspace("(‸") == nil)
    #expect(backspace("‸") == nil)
    #expect(backspace("[‸)") == nil)
    #expect(backspace("```‸```") == nil)
    #expect(backspace("(‸)", state: .fenceBody) == nil)
}

// MARK: Wrapping

@Test func wrapsTheSelectionAndKeepsItSelected() {
    #expect(type("*", "a ‹word› b") == "a *‹word›* b")
    #expect(type("_", "‹word›") == "_‹word›_")
    #expect(type("`", "‹code›") == "`‹code›`")
    #expect(type("~", "‹gone›") == "~‹gone›~")
    #expect(type("=", "‹mark›") == "=‹mark›=")
    #expect(type("(", "‹aside›") == "(‹aside›)")
    #expect(type("[", "‹text›") == "[‹text›]")
}

@Test func typingAsteriskTwiceMakesBold() {
    let once = type("*", "‹word›")!
    #expect(once == "*‹word›*")
    #expect(type("*", once) == "**‹word›**")
}

@Test func otherCharactersReplaceTheSelectionAsUsual() {
    #expect(type("a", "‹word›") == nil)
    #expect(type("\"", "‹word›") == nil)
    #expect(type(")", "‹word›") == nil)
}

@Test func noWrappingInsideCodeBlocks() {
    #expect(type("*", "‹word›", state: .fenceBody) == nil)
}

@Test func wrapsAUnicodeSelectionByUTF16Length() {
    #expect(type("*", "a ‹😀 é› b") == "a *‹😀 é›* b")
}

@Test func shiftedActionsKeepTheirShape() {
    let action = AutoPair.action(typing: "(", line: "x ", selection: NSRange(location: 2, length: 0), lineState: .normal)
    guard case .edit(let e)? = action?.shifted(by: 10) else { Issue.record("expected an edit"); return }
    #expect(e.range == NSRange(location: 12, length: 0))
    #expect(e.replacement == "()")
    #expect(e.selection == NSRange(location: 13, length: 0))
    #expect(AutoPair.Action.moveCursor(to: 3).shifted(by: 4) == .moveCursor(to: 7))
}
