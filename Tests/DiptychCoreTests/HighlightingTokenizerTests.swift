import Foundation
import Testing
@testable import DiptychCore

/// Token kinds paired with the exact text they cover.
private func spans(_ text: String) -> [(HighlightKind, String)] {
    let ns = text as NSString
    return MarkdownTokenizer.tokens(in: text).map { ($0.kind, ns.substring(with: $0.range)) }
}

private func texts(_ text: String, where match: (HighlightKind) -> Bool) -> [String] {
    spans(text).filter { match($0.0) }.map { $0.1 }
}

@Test func tokenizesATXHeadings() {
    let s = spans("# Title\n## Two ##\n####### seven\n#nospace")
    #expect(s.contains { $0.0 == .heading(1) && $0.1 == "# Title" })
    #expect(s.contains { $0.0 == .heading(2) && $0.1 == "## Two ##" })
    #expect(!s.contains { if case .heading(7) = $0.0 { return true } else { return false } })
    #expect(texts("#nospace") { $0 == .markup }.isEmpty)
    #expect(texts("# Title") { $0 == .markup } == ["#"])
    #expect(texts("## Two ##") { $0 == .markup } == ["##", "##"])
}

@Test func tokenizesSetextHeadings() {
    let s = spans("Heading one\n===\n\nHeading two\n---\n")
    #expect(s.contains { $0.0 == .heading(1) && $0.1 == "Heading one" })
    #expect(s.contains { $0.0 == .setextUnderline(1) && $0.1 == "===" })
    #expect(s.contains { $0.0 == .heading(2) && $0.1 == "Heading two" })
    #expect(s.contains { $0.0 == .setextUnderline(2) && $0.1 == "---" })
    // A --- with no paragraph above is a rule, not a setext underline.
    #expect(texts("para\n\n---") { $0 == .horizontalRule } == ["---"])
}

@Test func tokenizesEmphasisStrongStrike() {
    let text = "*a* and **b** and ~~c~~ and _d_ and __e__"
    #expect(texts(text) { $0 == .emphasis } == ["*a*", "_d_"])
    #expect(texts(text) { $0 == .strong } == ["**b**", "__e__"])
    #expect(texts(text) { $0 == .strikethrough } == ["~~c~~"])
    #expect(texts(text) { $0 == .markup }.count == 10)
}

@Test func tokenizesNestedEmphasis() {
    let text = "**bold with *nested italic* inside**"
    #expect(texts(text) { $0 == .strong } == [text])
    #expect(texts(text) { $0 == .emphasis } == ["*nested italic*"])
    // Triple: both strong and emphasis cover it.
    let triple = "***both***"
    #expect(texts(triple) { $0 == .strong }.count == 1)
    #expect(texts(triple) { $0 == .emphasis }.count == 1)
}

@Test func emphasisRespectsFlankingRules() {
    #expect(texts("2 * 3 * 4") { $0 == .emphasis }.isEmpty)
    #expect(texts("snake_case_name") { $0 == .emphasis }.isEmpty)
    #expect(texts("a\\*b\\*") { $0 == .emphasis }.isEmpty)
    #expect(texts("*unclosed") { $0 == .emphasis }.isEmpty)
}

@Test func tokenizesInlineCode() {
    let s = spans("use `*not em*` and ``a ` b`` ok")
    #expect(s.filter { $0.0 == .inlineCode }.map { $0.1 } == ["`*not em*`", "``a ` b``"])
    #expect(!s.contains { $0.0 == .emphasis })
    #expect(texts("`x`") { $0 == .markup } == ["`", "`"])
    #expect(texts("`unclosed") { $0 == .inlineCode }.isEmpty)
}

@Test func tokenizesFencedCode() {
    let text = "intro\n```swift\nlet *x* = 1\n```\nafter *em*"
    let s = spans(text)
    #expect(s.filter { $0.0 == .fenceDelimiter }.map { $0.1 } == ["```swift", "```"])
    #expect(s.filter { $0.0 == .fenceBody }.map { $0.1 } == ["let *x* = 1"])
    // `*` inside the fence is not emphasis, but after it is.
    #expect(s.filter { $0.0 == .emphasis }.map { $0.1 } == ["*em*"])
}

@Test func tokenizesTildeFencesAndLongerClosers() {
    let text = "~~~\nbody\n~~~~~\nnormal"
    let s = spans(text)
    #expect(s.filter { $0.0 == .fenceDelimiter }.map { $0.1 } == ["~~~", "~~~~~"])
    #expect(s.filter { $0.0 == .fenceBody }.map { $0.1 } == ["body"])
    // A shorter run does not close.
    let t = spans("````\na\n```\nb\n````")
    #expect(t.filter { $0.0 == .fenceBody }.map { $0.1 } == ["a\n```\nb"])
}

@Test func unclosedFenceRunsToEnd() {
    let s = spans("```\nline *a*\nline b")
    #expect(s.filter { $0.0 == .fenceBody }.map { $0.1 } == ["line *a*\nline b"])
    #expect(!s.contains { $0.0 == .emphasis })
}

@Test func backtickFenceInfoStringCannotContainBackticks() {
    // This is an inline code span, not a fence.
    let s = spans("``` not a fence ```")
    #expect(!s.contains { $0.0 == .fenceDelimiter })
}

@Test func tokenizesLinksAndImages() {
    let s = spans("[text](https://example.com \"title\") and ![alt](img.png)")
    #expect(s.contains { $0.0 == .linkText && $0.1 == "text" })
    #expect(s.contains { $0.0 == .linkURL && $0.1 == "https://example.com" })
    #expect(s.contains { $0.0 == .image && $0.1 == "![alt]" })
    #expect(s.contains { $0.0 == .linkURL && $0.1 == "img.png" })
}

@Test func linkTextCanContainEmphasis() {
    let s = spans("[some *em* text](u)")
    #expect(s.contains { $0.0 == .linkText && $0.1 == "some *em* text" })
    #expect(s.contains { $0.0 == .emphasis && $0.1 == "*em*" })
    // Underscores in a URL are not emphasis.
    #expect(!spans("[x](http://a.com/a_b_c)").contains { $0.0 == .emphasis })
}

@Test func tokenizesReferenceLinksAndDefinitions() {
    let s = spans("[text][ref]\n\n[ref]: https://example.com\n\n[^1]: A note\n\nText[^1]")
    #expect(s.contains { $0.0 == .linkText && $0.1 == "text" })
    #expect(s.contains { $0.0 == .linkURL && $0.1 == "ref" })
    #expect(s.contains { $0.0 == .linkURL && $0.1 == "https://example.com" })
    #expect(s.filter { $0.0 == .linkText && $0.1 == "^1" }.count == 2)
}

@Test func tokenizesAutolinks() {
    let s = spans("<https://example.com> <me@example.com> https://apple.com. www.example.org")
    #expect(s.filter { $0.0 == .autolink }.map { $0.1 } == ["<https://example.com>", "<me@example.com>", "https://apple.com", "www.example.org"])
    #expect(!s.contains { $0.0 == .htmlTag })
}

@Test func tokenizesHTMLTags() {
    let s = spans("<b>bold</b> <span class=\"a>b\">x</span> <!-- note -->")
    #expect(s.filter { $0.0 == .htmlTag }.map { $0.1 } == ["<b>", "</b>", "<span class=\"a>b\">", "</span>", "<!-- note -->"])
    #expect(texts("a < b and c > d") { $0 == .htmlTag }.isEmpty)
}

@Test func tokenizesBlockquotes() {
    let s = spans("> quote\n> > nested **b**")
    #expect(s.filter { $0.0 == .blockquoteMarker }.count == 3)
    #expect(s.contains { $0.0 == .strong && $0.1 == "**b**" })
}

@Test func tokenizesListMarkers() {
    let s = spans("- a\n* b\n+ c\n1. d\n2) e\n  - [x] done\n- [ ] todo")
    #expect(s.filter { $0.0 == .listMarker(.bullet) }.map { $0.1 } == ["-", "*", "+", "-", "-"])
    #expect(s.filter { $0.0 == .listMarker(.number) }.map { $0.1 } == ["1.", "2)"])
    #expect(s.filter { $0.0 == .listMarker(.task) }.map { $0.1 } == ["[x]", "[ ]"])
}

@Test func boldLineStartIsNotAListMarker() {
    let s = spans("**bold** at start\n*em* at start")
    #expect(!s.contains { if case .listMarker = $0.0 { return true } else { return false } })
}

@Test func tokenizesHorizontalRules() {
    let s = spans("a\n\n***\n\n___\n\n- - -\n")
    #expect(s.filter { $0.0 == .horizontalRule }.map { $0.1 } == ["***", "___", "- - -"])
}

@Test func tokenizesFrontMatter() {
    let text = "---\ntitle: X\ntags: [a]\n---\n# Body *em*"
    let s = spans(text)
    #expect(s.filter { $0.0 == .frontMatter }.map { $0.1 } == ["---\ntitle: X\ntags: [a]\n---"])
    #expect(s.contains { $0.0 == .heading(1) })
    #expect(s.contains { $0.0 == .emphasis })
    // `[a]` inside front matter is not a link token.
    #expect(!s.contains { $0.0 == .linkText })
}

@Test func unterminatedFrontMatterIsARule() {
    let s = spans("---\ntitle: X\n")
    #expect(!s.contains { $0.0 == .frontMatter })
}

@Test func tokensAreOuterFirst() {
    let toks = MarkdownTokenizer.tokens(in: "# Head **b**")
    #expect(toks.first?.kind == .heading(1))
    var lastLoc = -1
    for t in toks {
        #expect(t.range.location >= lastLoc)
        lastLoc = t.range.location
    }
}

@Test func handlesCRLFAndOffsetsAreUTF16() {
    let text = "# 😀 head\r\n**b**\r\n"
    let ns = text as NSString
    let toks = MarkdownTokenizer.tokens(in: text)
    let h = toks.first { $0.kind == .heading(1) }!
    #expect(ns.substring(with: h.range) == "# 😀 head")
    let b = toks.first { $0.kind == .strong }!
    #expect(ns.substring(with: b.range) == "**b**")
}

@Test func tokenizesSubRangeOfLinesConsistently() {
    let text = "intro\n```\ncode *x*\n```\nafter *em* para\nsecond\n===\n"
    let analysis = MarkdownAnalysis(text: text)
    #expect(analysis.lineStates[2] == .fenceBody)
    // Starting inside a fence must still know it is in one.
    let inside = analysis.tokens(inLines: 2..<3)
    #expect(inside.contains { $0.kind == .fenceBody })
    #expect(!inside.contains { $0.kind == .emphasis })
    // Starting at a setext underline still produces the heading above it.
    let setext = analysis.tokens(inLines: 6..<7)
    #expect(setext.contains { $0.kind == .heading(1) })
}

@Test func emptyAndWhitespaceTextsProduceNoTokens() {
    #expect(MarkdownTokenizer.tokens(in: "").isEmpty)
    #expect(MarkdownTokenizer.tokens(in: "  \n\n\t\n").isEmpty)
}

@Test func tokenizesTheShowcaseFixture() throws {
    // Locate Fixtures/showcase.md relative to this file.
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/showcase.md")
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
    let ns = text as NSString
    let toks = MarkdownTokenizer.tokens(in: text)
    #expect(!toks.isEmpty)
    for t in toks {
        #expect(t.range.location >= 0 && NSMaxRange(t.range) <= ns.length)
    }
    let kinds = Set(toks.map { $0.kind })
    #expect(kinds.contains(.frontMatter))
    #expect(kinds.contains(.heading(1)))
    #expect(kinds.contains(.fenceBody))
    #expect(kinds.contains(.strong))
    #expect(kinds.contains(.strikethrough))
    #expect(kinds.contains(.listMarker(.task)))
    #expect(kinds.contains(.blockquoteMarker))
}

@Test func tokenizerIsFastOnLargeInput() {
    var text = ""
    for s in 0..<400 {
        text += "## Section \(s)\n\nlorem ipsum **bold** and `code` and [link](https://example.com) dolor sit amet\n\n- item\n  - nested *item*\n\n```swift\nlet x = 1\n```\n\n"
    }
    let start = Date()
    let toks = MarkdownTokenizer.tokens(in: text)
    let elapsed = Date().timeIntervalSince(start)
    #expect(toks.count > 4000)
    #expect(elapsed < 2.0)
}
