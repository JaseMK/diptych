import Foundation

/// The result of matching a query against a file's name and folder.
public struct FuzzyMatch: Equatable, Sendable {
    /// Higher is better. Only meaningful relative to other matches of the same query.
    public var score: Int
    /// Matched characters in the file name, as UTF-16 ranges (ready for `NSAttributedString`), merged
    /// into runs and in ascending order.
    public var nameRanges: [NSRange]
    /// Matched characters in the folder, as UTF-16 ranges into the folder string.
    public var folderRanges: [NSRange]

    public init(score: Int, nameRanges: [NSRange] = [], folderRanges: [NSRange] = []) {
        self.score = score
        self.nameRanges = nameRanges
        self.folderRanges = folderRanges
    }
}

/// Fuzzy, case-insensitive subsequence matching for Quick Open (PLAN.md §10.2).
///
/// Every query character must appear in `folder + "/" + name`, in order. Among all the ways to place
/// them, the matcher picks the best-scoring one (a small dynamic programme, like fzf or Sublime Text):
///
/// - each matched character scores `matchScore`, plus `nameBonus` when it falls in the file name;
/// - a character at a word boundary scores extra: the start of the name or the path, after `/`, after
///   `-`, `_`, a space or `.`, or at a camelCase change (`quickOpen` → `O`);
/// - a character right after the previous match scores `consecutiveBonus`;
/// - a gap between two matches costs `gapOpen` plus `gapExtend` per further skipped character;
/// - the first match costs one point per character before it (capped), counted from the start of the
///   name when it is in the name and from the start of the path when it is in the folder.
///
/// Matching ignores case and accents ("cafe" finds `Café.md`), and whitespace in the query is ignored,
/// so "quick open" finds `quick-open.md`.
public enum FuzzyMatcher {
    public static let matchScore = 16
    public static let nameBonus = 12
    public static let nameStartBonus = 30
    public static let pathStartBonus = 24
    public static let slashBonus = 24
    public static let separatorBonus = 20
    public static let camelCaseBonus = 20
    public static let consecutiveBonus = 20
    public static let gapOpen = 6
    public static let gapExtend = 1
    public static let maxLeadPenalty = 20

    /// A query, folded for matching. Prepare it once per keystroke and reuse it for every file.
    public struct Query: Sendable, Equatable {
        public let characters: [Character]
        public var isEmpty: Bool { characters.isEmpty }

        public init(_ text: String) {
            characters = text.filter { !$0.isWhitespace }.map(FuzzyMatcher.fold)
        }
    }

    /// A file's name and folder, folded for matching. Prepare it once and reuse it for every query.
    public struct Text: Sendable, Equatable {
        /// Folded characters of `folder + "/" + name` (or just `name` when the folder is empty).
        let folded: [Character]
        /// Per character: the bonus for starting a word there.
        let boundary: [Int]
        /// Per character: UTF-16 offset within its own component (folder or name).
        let utf16Offset: [Int]
        /// Per character: UTF-16 length.
        let utf16Length: [Int]
        /// Index (in characters) of the name's first character.
        let nameStart: Int

        public init(name: String, folder: String) {
            var folded: [Character] = []
            var boundary: [Int] = []
            var offsets: [Int] = []
            var lengths: [Int] = []
            var previous: Character?

            func append(_ component: String, startBonus: Int) {
                var offset = 0
                for (index, c) in component.enumerated() {
                    folded.append(FuzzyMatcher.fold(c))
                    boundary.append(index == 0 ? startBonus : FuzzyMatcher.boundaryBonus(previous: previous, current: c))
                    let length = c.utf16.count
                    offsets.append(offset)
                    lengths.append(length)
                    offset += length
                    previous = c
                }
            }

            if !folder.isEmpty {
                append(folder, startBonus: FuzzyMatcher.pathStartBonus)
                // The separator between folder and name. It can be matched (a query may contain "/").
                folded.append("/")
                boundary.append(FuzzyMatcher.boundaryBonus(previous: previous, current: "/"))
                offsets.append(-1)
                lengths.append(0)
                previous = "/"
            }
            nameStart = folded.count
            append(name, startBonus: FuzzyMatcher.nameStartBonus)

            self.folded = folded
            self.boundary = boundary
            self.utf16Offset = offsets
            self.utf16Length = lengths
        }
    }

    /// Matches `query` against a file. Returns nil when the query is not a subsequence of the path.
    /// An empty query matches everything with score 0 and no ranges.
    public static func match(_ query: String, name: String, folder: String) -> FuzzyMatch? {
        match(Query(query), Text(name: name, folder: folder))
    }

    public static func match(_ query: Query, _ text: Text) -> FuzzyMatch? {
        let q = query.characters
        let t = text.folded
        let m = q.count, n = t.count
        if m == 0 { return FuzzyMatch(score: 0) }
        guard m <= n, isSubsequence(q, of: t) else { return nil }

        let impossible = Int.min / 4
        // h[i*n + j]: best score with query[i] matched at text[j]. back[i*n + j]: where query[i-1] was.
        var h = [Int](repeating: impossible, count: m * n)
        var back = [Int](repeating: -1, count: m * n)

        for j in 0..<n where t[j] == q[0] {
            let lead = j >= text.nameStart ? j - text.nameStart : j
            h[j] = charScore(text, j) - min(lead, maxLeadPenalty)
        }
        if m > 1 {
            for i in 1..<m {
                let row = i * n, prevRow = (i - 1) * n
                // Best way to reach position j through a gap: max over k ≤ j-2 of
                // h[i-1][k] - gapOpen - gapExtend * (j - 2 - k).
                var gap = impossible
                var gapFrom = -1
                for j in i..<n {
                    if j >= 2 {
                        if gap > impossible { gap -= gapExtend }
                        let opened = h[prevRow + j - 2]
                        if opened > impossible, opened - gapOpen > gap {
                            gap = opened - gapOpen
                            gapFrom = j - 2
                        }
                    }
                    guard t[j] == q[i] else { continue }
                    let previous = h[prevRow + j - 1]
                    let consecutive = previous > impossible ? previous + consecutiveBonus : impossible
                    if consecutive == impossible && gap == impossible { continue }
                    if consecutive >= gap {
                        h[row + j] = consecutive + charScore(text, j)
                        back[row + j] = j - 1
                    } else {
                        h[row + j] = gap + charScore(text, j)
                        back[row + j] = gapFrom
                    }
                }
            }
        }

        // Best end position (the first one on ties, so the result is deterministic).
        let lastRow = (m - 1) * n
        var bestEnd = -1
        var bestScore = impossible
        for j in (m - 1)..<n where h[lastRow + j] > bestScore {
            bestScore = h[lastRow + j]
            bestEnd = j
        }
        guard bestEnd >= 0 else { return nil }

        var positions = [Int](repeating: 0, count: m)
        var j = bestEnd
        for i in stride(from: m - 1, through: 0, by: -1) {
            positions[i] = j
            j = back[i * n + j]
        }
        let (nameRanges, folderRanges) = ranges(for: positions, in: text)
        return FuzzyMatch(score: bestScore, nameRanges: nameRanges, folderRanges: folderRanges)
    }

    // MARK: - Helpers

    /// Case- and accent-insensitive folding of one character: "É" and "é" become "e", "İ" becomes "i".
    /// A character that folds to more than one (such as "ß" → "ss") is only lowercased.
    static func fold(_ c: Character) -> Character {
        if let ascii = c.asciiValue {
            return (65...90).contains(ascii) ? Character(UnicodeScalar(ascii + 32)) : c
        }
        let folded = String(c).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        if folded.count == 1 { return Character(folded) }
        let lower = c.lowercased()
        return lower.count == 1 ? Character(lower) : c
    }

    static func boundaryBonus(previous: Character?, current: Character) -> Int {
        guard let previous else { return 0 }
        if previous == "/" { return slashBonus }
        if previous == "-" || previous == "_" || previous == "." || previous.isWhitespace { return separatorBonus }
        if previous.isLowercase && current.isUppercase { return camelCaseBonus }
        return 0
    }

    private static func charScore(_ text: Text, _ j: Int) -> Int {
        matchScore + (j >= text.nameStart ? nameBonus : 0) + text.boundary[j]
    }

    private static func isSubsequence(_ q: [Character], of t: [Character]) -> Bool {
        var i = 0
        for c in t where c == q[i] {
            i += 1
            if i == q.count { return true }
        }
        return false
    }

    /// Turns matched character positions into merged UTF-16 ranges, split between folder and name.
    private static func ranges(for positions: [Int], in text: Text) -> ([NSRange], [NSRange]) {
        var name: [NSRange] = []
        var folder: [NSRange] = []
        for p in positions where text.utf16Length[p] > 0 {   // the folder/name separator has no range
            let range = NSRange(location: text.utf16Offset[p], length: text.utf16Length[p])
            if p >= text.nameStart { merge(range, into: &name) } else { merge(range, into: &folder) }
        }
        return (name, folder)
    }

    private static func merge(_ range: NSRange, into ranges: inout [NSRange]) {
        if let last = ranges.last, NSMaxRange(last) == range.location {
            ranges[ranges.count - 1].length += range.length
        } else {
            ranges.append(range)
        }
    }
}
