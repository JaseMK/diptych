import Foundation
import Testing
@testable import DiptychCore

@Test func statsEmpty() {
    #expect(TextStats.compute("") == .zero)
    #expect(TextStats.zero.readingMinutes == 0)
}

@Test func statsBasicWords() {
    let s = TextStats.compute("Hello, world!  This is\ta test.\nSecond line")
    #expect(s.words == 8)
    #expect(s.characters == "Hello, world!  This is\ta test.Second line".count)
}

@Test func statsPunctuationAndMarkdownTokens() {
    // Lone symbols are not words; contractions and hyphenations are one word.
    #expect(TextStats.compute("# - * > --- don't well-known").words == 2)
    #expect(TextStats.compute("a.b c_d").words == 2)
    #expect(TextStats.compute("3.14 42").words == 2)
}

@Test func statsUnicode() {
    #expect(TextStats.compute("Zażółć gęślą jaźń").words == 3)
    #expect(TextStats.compute("日本語のテキスト").words == 8)
    #expect(TextStats.compute("한국어 텍스트").words == 2)
    // Grapheme clusters: one family emoji, one flag and one accented letter are one character each.
    #expect(TextStats.compute("👨‍👩‍👧‍👦🇨🇭e\u{301}").characters == 3)
    #expect(TextStats.compute("a\u{00A0}b").words == 2)
}

@Test func statsLineBreaksNotCounted() {
    #expect(TextStats.compute("a\r\nb\rc\n").characters == 3)
}

@Test func statsReadingTime() {
    #expect(TextStats(words: 1, characters: 1).readingMinutes == 1)
    #expect(TextStats(words: 230, characters: 0).readingMinutes == 1)
    #expect(TextStats(words: 345, characters: 0).readingMinutes == 2)   // 1.5 rounds up
    #expect(TextStats(words: 2300, characters: 0).readingMinutes == 10)
}

@Test func statsFastOnOneMegabyte() {
    let unit = "lorem ipsum dolor sit amet consectetur **bold** and `code` and [link](https://example.com).\n"
    let text = String(repeating: unit, count: 1_000_000 / unit.utf8.count)
    let start = Date()
    let s = TextStats.compute(text)
    #expect(s.words > 100_000)
    #expect(Date().timeIntervalSince(start) < 1.0)
}
