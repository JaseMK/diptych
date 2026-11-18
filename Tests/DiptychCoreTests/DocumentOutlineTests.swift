import Foundation
import Testing
@testable import DiptychCore

private func titles(_ text: String) -> [String] { Outline.entries(in: text).map(\.title) }

@Test func outlineAtxHeadings() {
    let e = Outline.entries(in: "# One\n\ntext\n\n## Two ##\n###### Six\n####### seven\n#NoSpace\n")
    #expect(e == [
        OutlineEntry(level: 1, title: "One", line: 0),
        OutlineEntry(level: 2, title: "Two", line: 4),
        OutlineEntry(level: 6, title: "Six", line: 5),
    ])
}

@Test func outlineAtxEdgeCases() {
    #expect(titles("   ## indented three\n") == ["indented three"])
    #expect(titles("    # code, not a heading\n").isEmpty)
    #expect(titles("# Trailing hashes # # \n") == ["Trailing hashes #"])
    #expect(titles("## C#\n") == ["C#"])
    #expect(titles("#\n##  \n").isEmpty)
    #expect(titles("# **Bold** and `code` and [link](http://x.y) ![img](a.png)\n") == ["Bold and code and link img"])
}

@Test func outlineSetextHeadings() {
    let e = Outline.entries(in: "Title\n=====\n\nSub\n---\n\nmulti\nline\n---\n")
    #expect(e == [
        OutlineEntry(level: 1, title: "Title", line: 0),
        OutlineEntry(level: 2, title: "Sub", line: 3),
        OutlineEntry(level: 2, title: "multi line", line: 6),
    ])
}

@Test func outlineThematicBreakIsNotAHeading() {
    #expect(titles("para\n\n---\n\nmore\n\n***\n").isEmpty)
    #expect(titles("- item\n---\n").isEmpty)
}

@Test func outlineSkipsFencedCode() {
    let text = "# A\n```\n# not a heading\n```\n# B\n~~~md\n## nope\n~~~\n````\n```\n# still code\n````\n# C\n"
    #expect(titles(text) == ["A", "B", "C"])
    #expect(Outline.entries(in: text).map(\.line) == [0, 4, 12])
}

@Test func outlineUnclosedFenceSwallowsRest() {
    #expect(titles("# A\n```\n# B\n") == ["A"])
}

@Test func outlineSkipsFrontMatter() {
    let text = "---\ntitle: X\n# comment in yaml\n---\n# Real\n"
    #expect(Outline.entries(in: text) == [OutlineEntry(level: 1, title: "Real", line: 4)])
    // `---` later in the file is not front matter.
    #expect(titles("# A\n\n---\n# B\n---\n") == ["A", "B"])
}

@Test func outlineSkipsHTMLComments() {
    #expect(titles("<!--\n# hidden\n-->\n# Shown\n<!-- # one line -->\n# Also\n") == ["Shown", "Also"])
}

@Test func outlineSkipsHTMLBlocks() {
    #expect(titles("<div>\n# inside html\n</div>\n\n# After\n") == ["After"])
}

@Test func outlineIgnoresContainers() {
    #expect(titles("> # quoted\n\n- # in list\n\n# Top\n") == ["Top"])
}

@Test func outlineLineEndings() {
    #expect(Outline.entries(in: "# A\r\n\r\n## B\r\n").map(\.line) == [0, 2])
    #expect(Outline.entries(in: "# A\r\r## B\r").map(\.line) == [0, 2])
}

@Test func outlineEmptyAndUnicode() {
    #expect(Outline.entries(in: "").isEmpty)
    #expect(titles("# 日本語の見出し\n## Émoji 🎉\n") == ["日本語の見出し", "Émoji 🎉"])
}

@Test func outlineCurrentIndex() {
    let e = [OutlineEntry(level: 1, title: "A", line: 2), OutlineEntry(level: 2, title: "B", line: 10),
             OutlineEntry(level: 2, title: "C", line: 20)]
    #expect(Outline.currentIndex(in: e, atLine: 0) == nil)
    #expect(Outline.currentIndex(in: e, atLine: 1.9) == nil)
    #expect(Outline.currentIndex(in: e, atLine: 2) == 0)
    #expect(Outline.currentIndex(in: e, atLine: 9.99) == 0)
    #expect(Outline.currentIndex(in: e, atLine: 10.2) == 1)
    #expect(Outline.currentIndex(in: e, atLine: 500) == 2)
    #expect(Outline.currentIndex(in: [], atLine: 3) == nil)
}

@Test func outlineIsFastOnLargeInput() {
    var text = ""
    for s in 0..<400 {
        text += "## Section \(s)\n\n" + String(repeating: "lorem ipsum dolor sit amet **bold**\n", count: 40) + "```swift\nlet x = 1\n```\n"
    }
    let start = Date()
    let e = Outline.entries(in: text)
    #expect(e.count == 400)
    #expect(Date().timeIntervalSince(start) < 1.0)
}

@Suite struct OutlineFrontMatterRuleTests {
    @Test func unclosedOpeningRuleIsNotFrontMatter() {
        let entries = Outline.entries(in: "---\n# Title\n\nText\n")
        #expect(entries.map(\.title) == ["Title"])
    }

    @Test func nonYAMLBetweenRulesIsNotFrontMatter() {
        let entries = Outline.entries(in: "---\nJust a sentence\n---\n# Next\n")
        #expect(entries.map(\.title) == ["Just a sentence", "Next"])
    }

    @Test func closedYAMLFrontMatterIsSkipped() {
        let entries = Outline.entries(in: "---\ntitle: x\n---\n# Real\n")
        #expect(entries.map(\.title) == ["Real"])
        #expect(entries.first?.line == 3)
    }
}
