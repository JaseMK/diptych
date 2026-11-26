import Foundation
import Testing
@testable import DiptychCore

/// Ranks `paths` ("folder/name.md" or "name.md") for `query` and returns them in order.
private func ranked(_ query: String, _ paths: [String], recent: Set<String> = []) -> [String] {
    let candidates = paths.map { path -> QuickOpenCandidate in
        let folder = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        return QuickOpenCandidate(QuickOpenItem(url: URL(fileURLWithPath: "/root/" + path), name: name,
                                                folder: folder, isRecent: recent.contains(path)))
    }
    return QuickOpenRanker.rank(query, in: candidates).results.map(\.item.displayPath)
}

private func score(_ query: String, _ path: String) -> Int? {
    let folder = (path as NSString).deletingLastPathComponent
    return FuzzyMatcher.match(query, name: (path as NSString).lastPathComponent, folder: folder)?.score
}

/// The matched characters of `name`, wrapped in [brackets].
private func highlighted(_ query: String, name: String, folder: String = "") -> String {
    guard let match = FuzzyMatcher.match(query, name: name, folder: folder) else { return "nil" }
    func mark(_ s: String, _ ranges: [NSRange]) -> String {
        let ns = NSMutableString(string: s)
        for r in ranges.reversed() {
            ns.insert("]", at: NSMaxRange(r))
            ns.insert("[", at: r.location)
        }
        return ns as String
    }
    let n = mark(name, match.nameRanges)
    return folder.isEmpty ? n : mark(folder, match.folderRanges) + "/" + n
}

@Suite("Quick Open matching")
struct QuickOpenMatcherTests {
    // MARK: Matching

    @Test func subsequenceCaseInsensitive() {
        #expect(score("RDM", "readme.md") != nil)
        #expect(score("readme", "README.md") != nil)
        #expect(score("rmd", "readme.md") != nil)
        #expect(score("dr", "readme.md") == nil)          // out of order
        #expect(score("readmex", "readme.md") == nil)     // missing character
        #expect(score("readme.markdown", "readme.md") == nil)   // longer than the text
    }

    @Test func emptyQueryMatchesEverything() {
        #expect(FuzzyMatcher.match("", name: "a.md", folder: "x") == FuzzyMatch(score: 0))
        #expect(FuzzyMatcher.match("   ", name: "a.md", folder: "") == FuzzyMatch(score: 0))
    }

    @Test func whitespaceInQueryIsIgnored() {
        #expect(highlighted("quick open", name: "quick-open.md") == "[quick]-[open].md")
    }

    @Test func queryCanSpanFolderAndName() {
        #expect(highlighted("docsguide", name: "guide.md", folder: "docs") == "[docs]/[guide].md")
        // A "/" in the query matches the separator, which has no range of its own.
        #expect(highlighted("docs/g", name: "guide.md", folder: "docs") == "[docs]/[g]uide.md")
    }

    // MARK: Scoring order

    @Test func nameBeatsFolder() {
        #expect(ranked("notes", ["notes/todo.md", "work/notes.md"]) == ["work/notes.md", "notes/todo.md"])
    }

    @Test func consecutiveBeatsScattered() {
        #expect(ranked("read", ["rxexaxd.md", "readme.md"]) == ["readme.md", "rxexaxd.md"])
    }

    @Test func wordBoundariesBeatMidWord() {
        #expect(ranked("qo", ["aqoz.md", "quick-open.md"]) == ["quick-open.md", "aqoz.md"])
        #expect(ranked("qo", ["aqoz.md", "QuickOpen.md"]) == ["QuickOpen.md", "aqoz.md"])
        #expect(ranked("qo", ["aqoz.md", "quick_open.md"]) == ["quick_open.md", "aqoz.md"])
        #expect(ranked("qo", ["aqoz.md", "quick open.md"]) == ["quick open.md", "aqoz.md"])
    }

    @Test func boundaryAfterSlashInFolder() {
        // "ag" at the starts of "api" and "guides" beats "ag" in the middle of "xagx".
        #expect(ranked("ag", ["xagxyz/z.md", "api/guides/z.md"]) == ["api/guides/z.md", "xagxyz/z.md"])
    }

    @Test func nearerTheStartWins() {
        #expect(ranked("abc", ["x-abc.md", "abc-x.md"]) == ["abc-x.md", "x-abc.md"])
        #expect(ranked("plan", ["my-old-plan.md", "plan-b.md"]) == ["plan-b.md", "my-old-plan.md"])
    }

    @Test func exactNameRanksFirst() {
        let paths = ["docs/showcase-notes.md", "showcase.md", "sub/show-case.md", "archive/s/h/o/w.md"]
        #expect(ranked("showcase", paths).first == "showcase.md")
    }

    @Test func tiesBreakByShorterPathThenAlphabetically() {
        // Same score: the match is entirely in the name, the folders don't matter.
        #expect(score("a", "x/a.md") == score("a", "xyz/a.md"))
        #expect(ranked("a", ["xyz/a.md", "x/a.md"]) == ["x/a.md", "xyz/a.md"])
        // Case-insensitive first, exact second ("B" < "b" in code points).
        #expect(ranked("a", ["c/a.md", "b/a.md", "B/a.md"]) == ["B/a.md", "b/a.md", "c/a.md"])
    }

    @Test func orderDoesNotDependOnInputOrder() {
        let paths = ["a/notes.md", "b/notes.md", "notes.md", "n/o/t/e/s.md", "nope.md", "my-notes.md",
                     "NoteS.md", "x/notes.markdown", "z/nOtes.md", "notes/index.md"]
        let expected = ranked("notes", paths)
        var generator = SeededGenerator(seed: 42)
        for _ in 0..<20 {
            #expect(ranked("notes", paths.shuffled(using: &generator)) == expected)
        }
        #expect(ranked("", paths) == paths)   // empty query keeps the catalog order
    }

    @Test func recentDocumentsGetASmallBonus() {
        #expect(ranked("a", ["x/a.md", "y/a.md"], recent: ["y/a.md"]) == ["y/a.md", "x/a.md"])
        // ... but not enough to beat a much better match.
        #expect(ranked("readme", ["r/e/a/d/m/e.md", "readme.md"], recent: ["r/e/a/d/m/e.md"]).first == "readme.md")
    }

    @Test func limitAndTotal() {
        let paths = (0..<120).map { "file\($0).md" }
        let candidates = paths.map { QuickOpenCandidate(QuickOpenItem(url: URL(fileURLWithPath: "/" + $0), name: $0, folder: "", isRecent: false)) }
        let ranking = QuickOpenRanker.rank("file", in: candidates)
        #expect(ranking.results.count == QuickOpenRanker.defaultLimit)
        #expect(ranking.totalMatches == 120)
        #expect(QuickOpenRanker.rank("", in: candidates, limit: 10).results.count == 10)
        #expect(QuickOpenRanker.rank("zzz", in: candidates).totalMatches == 0)
    }

    // MARK: Highlight ranges

    @Test func highlightRangesAreMergedRuns() {
        #expect(highlighted("readme", name: "readme.md") == "[readme].md")
        #expect(highlighted("rme", name: "readme.md") == "[r]ead[me].md")
        #expect(highlighted("qo", name: "QuickOpen.md") == "[Q]uick[O]pen.md")
    }

    @Test func highlightPrefersWordStarts() {
        // "md" is best matched by the extension (boundary after "." and consecutive).
        #expect(highlighted("md", name: "readme.md") == "readme.[md]")
        #expect(highlighted("op", name: "quick-open-plan.md") == "quick-[op]en-plan.md")
        #expect(highlighted("qop", name: "quick-open-plan.md") == "[q]uick-[op]en-plan.md")
    }

    @Test func highlightRangesSplitFolderAndName() {
        let match = FuzzyMatcher.match("dg", name: "guide.md", folder: "docs")!
        #expect(match.folderRanges == [NSRange(location: 0, length: 1)])
        #expect(match.nameRanges == [NSRange(location: 0, length: 1)])
    }

    @Test func accentsAreIgnored() {
        #expect(highlighted("cafe", name: "café.md") == "[café].md")
        #expect(highlighted("CAFE", name: "Café.md") == "[Café].md")
        #expect(highlighted("café", name: "cafe.md") == "[cafe].md")
        #expect(highlighted("resume", name: "Résumé notes.md") == "[Résumé] notes.md")
        // Decomposed "é" (e + combining accent) is one character of two UTF-16 units.
        #expect(FuzzyMatcher.match("e", name: "e\u{301}.md", folder: "")?.nameRanges == [NSRange(location: 0, length: 2)])
        #expect(highlighted("uber", name: "Über.md", folder: "Zürich") == "Zürich/[Über].md")
    }

    @Test func dottedCapitalIFoldsToI() {
        #expect(highlighted("istanbul", name: "İstanbul.md") == "[İstanbul].md")
        #expect(highlighted("İST", name: "istanbul.md") == "[ist]anbul.md")
    }

    @Test func foldingKeepsCharactersThatExpand() {
        // "ß" folds to "ss" (two letters), so it is only lowercased and matches itself.
        #expect(highlighted("ß", name: "Straße.md") == "Stra[ß]e.md")
    }

    @Test func highlightRangesAreUTF16() {
        // "😀" is two UTF-16 units; "é" (precomposed) is one.
        let match = FuzzyMatcher.match("n", name: "😀notes.md", folder: "")!
        #expect(match.nameRanges == [NSRange(location: 2, length: 1)])
        let accent = FuzzyMatcher.match("ÉT", name: "été.md", folder: "")!
        #expect(accent.nameRanges == [NSRange(location: 0, length: 2)])
        let folder = FuzzyMatcher.match("x", name: "a.md", folder: "😀/x")!
        #expect(folder.folderRanges == [NSRange(location: 3, length: 1)])
        #expect(folder.nameRanges.isEmpty)
    }
}

/// A small deterministic random generator for shuffling.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
