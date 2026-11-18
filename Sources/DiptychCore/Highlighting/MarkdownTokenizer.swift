import Foundation

public enum ListMarkerStyle: Sendable, Hashable {
    case bullet, number
    /// The `[ ]` / `[x]` box after a list marker.
    case task
}

/// What a highlighted span is. Tokens may overlap: an outer token (e.g. `.heading`) always comes before
/// the tokens nested inside it, so applying them in order lets inner styling win.
public enum HighlightKind: Sendable, Hashable {
    /// Whole ATX heading line, including its `#` markers. Also used for the text lines of a setext heading.
    case heading(Int)
    /// The `===` / `---` line under a setext heading (level 1 / 2).
    case setextUnderline(Int)
    /// Span including its delimiters.
    case emphasis, strong, strikethrough
    /// Whole code span including backticks.
    case inlineCode
    /// An opening or closing fence line, including any info string.
    case fenceDelimiter
    /// The lines between fences (one token per contiguous run).
    case fenceBody
    /// The text of a link or footnote reference, without brackets.
    case linkText
    /// The destination of a link/image, or the label of a reference link, without delimiters.
    case linkURL
    /// `![alt]`, including the `!` and brackets (the destination is a separate `.linkURL`).
    case image
    /// `<https://…>`, `<a@b.c>` or a bare `http(s)://` / `www.` URL.
    case autolink
    /// A single `>`.
    case blockquoteMarker
    case listMarker(ListMarkerStyle)
    case horizontalRule
    /// An inline HTML tag or comment.
    case htmlTag
    /// A whole YAML front matter block, delimiters included.
    case frontMatter
    /// Delimiter characters of another construct: `#`, `*`, `_`, `~~`, backticks, brackets, parentheses.
    case markup
}

public struct HighlightToken: Sendable, Equatable {
    public var kind: HighlightKind
    /// UTF-16 range in the analysed text.
    public var range: NSRange
    public init(kind: HighlightKind, range: NSRange) {
        self.kind = kind
        self.range = range
    }
}

/// Block-level state of a line, used to keep fenced code and front matter consistent.
public enum MarkdownLineState: UInt8, Sendable {
    case normal, frontMatter, fenceOpen, fenceBody, fenceClose
}

/// Pure, line-based Markdown tokenizer. See `MarkdownAnalysis` to tokenise a sub-range of lines.
public enum MarkdownTokenizer {
    public static func tokens(in text: String) -> [HighlightToken] {
        MarkdownAnalysis(text: text).tokens()
    }
}

/// An analysed snapshot of a text: its line index and per-line block state. Cheap to build (one pass),
/// and can then produce tokens for any range of lines without rescanning the whole document.
public struct MarkdownAnalysis: Sendable {
    public let units: [UInt16]
    public let lineIndex: LineIndex
    public let lineStates: [MarkdownLineState]

    public init(text: String) {
        self.init(units: Array(text.utf16))
    }

    public init(units: [UInt16]) {
        self.units = units
        let index = LineIndex(utf16: units)
        self.lineIndex = index
        self.lineStates = MarkdownAnalysis.computeStates(units, index)
    }

    /// Tokens for the whole text.
    public func tokens() -> [HighlightToken] {
        tokens(inLines: 0..<lineIndex.lineCount)
    }

    /// Tokens for the given 0-based lines. Tokens from a few preceding paragraph lines may be included
    /// (a setext underline changes how earlier lines look), and tokens may extend past the range.
    public func tokens(inLines lines: Range<Int>) -> [HighlightToken] {
        let n = lineIndex.lineCount
        let lo = max(0, lines.lowerBound)
        let hi = min(n, lines.upperBound)
        guard lo < hi else { return [] }

        var start = lo
        var back = 0
        while start > 0, back < 50, lineStates[start - 1] == .normal, !isBlank(start - 1) {
            start -= 1
            back += 1
        }

        var out: [HighlightToken] = []
        var paraStart: Int? = nil
        var i = start
        while i < hi {
            switch lineStates[i] {
            case .fenceOpen, .fenceClose:
                add(&out, .fenceDelimiter, lineIndex.contentRange(ofLine: i))
                paraStart = nil
                i += 1
            case .fenceBody, .frontMatter:
                let state = lineStates[i]
                var j = i
                while j < hi, lineStates[j] == state { j += 1 }
                let a = lineIndex.lineStarts[i]
                let b = lineIndex.contentEnds[j - 1]
                add(&out, state == .fenceBody ? .fenceBody : .frontMatter, a, b)
                paraStart = nil
                i = j
            case .normal:
                normalLine(i, &out, &paraStart)
                i += 1
            }
        }
        // Outer tokens must come first. Sort by location, then longer first; stable for ties.
        var keyed = out.enumerated().map { ($0.offset, $0.element) }
        keyed.sort {
            let a = $0.1.range, b = $1.1.range
            if a.location != b.location { return a.location < b.location }
            if a.length != b.length { return a.length > b.length }
            return $0.0 < $1.0
        }
        return keyed.map { $0.1 }
    }

    // MARK: - Block states (pass 1)

    private static func computeStates(_ u: [UInt16], _ index: LineIndex) -> [MarkdownLineState] {
        let n = index.lineCount
        var states = [MarkdownLineState](repeating: .normal, count: n)
        var i = 0

        func isDashes(_ line: Int) -> Bool {
            var p = index.lineStarts[line]
            let e = index.contentEnds[line]
            guard e - p >= 3, u[p] == 0x2D, u[p + 1] == 0x2D, u[p + 2] == 0x2D else { return false }
            p += 3
            while p < e { if u[p] != 0x20 && u[p] != 0x09 { return false }; p += 1 }
            return true
        }
        func isDots(_ line: Int) -> Bool {
            let p = index.lineStarts[line]
            let e = index.contentEnds[line]
            guard e - p == 3 else { return false }
            return u[p] == 0x2E && u[p + 1] == 0x2E && u[p + 2] == 0x2E
        }

        if n > 1, isDashes(0) {
            var j = 1
            while j < n, !(isDashes(j) || isDots(j)) { j += 1 }
            if j < n {
                for k in 0...j { states[k] = .frontMatter }
                i = j + 1
            }
        }

        var fenceChar: UInt16 = 0
        var fenceLen = 0
        while i < n {
            let s = index.lineStarts[i]
            let e = index.contentEnds[i]
            if fenceChar != 0 {
                if let f = fenceRun(u, s, e), f.char == fenceChar, f.length >= fenceLen, f.restBlank {
                    states[i] = .fenceClose
                    fenceChar = 0
                } else {
                    states[i] = .fenceBody
                }
            } else if let f = fenceRun(u, s, e), f.length >= 3, f.validOpener {
                states[i] = .fenceOpen
                fenceChar = f.char
                fenceLen = f.length
            }
            i += 1
        }
        return states
    }

    /// A run of ``` or ~~~ after optional indentation.
    private static func fenceRun(_ u: [UInt16], _ s: Int, _ e: Int) -> (char: UInt16, length: Int, restBlank: Bool, validOpener: Bool)? {
        var p = s
        while p < e, u[p] == 0x20 || u[p] == 0x09 { p += 1 }
        guard p < e, u[p] == 0x60 || u[p] == 0x7E else { return nil }
        let ch = u[p]
        var q = p
        while q < e, u[q] == ch { q += 1 }
        let len = q - p
        guard len >= 3 else { return nil }
        var blank = true
        var hasBacktick = false
        var r = q
        while r < e {
            if u[r] != 0x20 && u[r] != 0x09 { blank = false }
            if u[r] == 0x60 { hasBacktick = true }
            r += 1
        }
        return (ch, len, blank, !(ch == 0x60 && hasBacktick))
    }

    // MARK: - Helpers

    private func isBlank(_ line: Int) -> Bool {
        var p = lineIndex.lineStarts[line]
        let e = lineIndex.contentEnds[line]
        while p < e { if units[p] != 0x20 && units[p] != 0x09 { return false }; p += 1 }
        return true
    }

    private func add(_ out: inout [HighlightToken], _ kind: HighlightKind, _ a: Int, _ b: Int) {
        if b > a { out.append(HighlightToken(kind: kind, range: NSRange(location: a, length: b - a))) }
    }

    private func add(_ out: inout [HighlightToken], _ kind: HighlightKind, _ r: NSRange) {
        if r.length > 0 { out.append(HighlightToken(kind: kind, range: r)) }
    }

    // MARK: - Normal lines

    private func normalLine(_ i: Int, _ out: inout [HighlightToken], _ paraStart: inout Int?) {
        let u = units
        let cs = lineIndex.lineStarts[i]
        let ce = lineIndex.contentEnds[i]

        var q = cs
        var cols = 0
        while q < ce, u[q] == 0x20 || u[q] == 0x09 {
            cols += u[q] == 0x09 ? 4 : 1
            q += 1
        }
        if q >= ce {
            paraStart = nil
            return
        }

        // Setext underline: only for a plain paragraph directly above.
        if let ps = paraStart, cols <= 3, let level = setextLevel(q, ce) {
            add(&out, .setextUnderline(level), q, trimEnd(q, ce))
            let first = firstNonBlank(lineIndex.lineStarts[ps], lineIndex.contentEnds[ps])
            add(&out, .heading(level), first, lineIndex.contentEnds[i - 1])
            paraStart = nil
            return
        }

        // Container prefixes: block quote markers and list markers.
        var prefixed = false
        while q < ce {
            if isHorizontalRule(q, ce) {
                add(&out, .horizontalRule, q, trimEnd(q, ce))
                paraStart = nil
                return
            }
            if u[q] == 0x3E {  // >
                add(&out, .blockquoteMarker, q, q + 1)
                q += 1
                if q < ce, u[q] == 0x20 { q += 1 }
                prefixed = true
            } else if let m = listMarker(q, ce) {
                add(&out, .listMarker(m.style), q, m.markerEnd)
                q = m.contentStart
                if let box = m.taskBox {
                    add(&out, .listMarker(.task), box.start, box.end)
                    q = box.next
                }
                prefixed = true
            } else {
                break
            }
            while q < ce, u[q] == 0x20 || u[q] == 0x09 { q += 1 }
        }
        if q >= ce {
            paraStart = nil
            return
        }

        // ATX heading.
        if u[q] == 0x23 {
            var h = q
            while h < ce, u[h] == 0x23 { h += 1 }
            let level = h - q
            if level <= 6, h == ce || u[h] == 0x20 || u[h] == 0x09 {
                let end = trimEnd(q, ce)
                add(&out, .heading(level), q, end)
                add(&out, .markup, q, h)
                var textEnd = end
                // Optional closing sequence of #s preceded by whitespace.
                var c = end
                while c > h, u[c - 1] == 0x23 { c -= 1 }
                if c < end, c > h, u[c - 1] == 0x20 || u[c - 1] == 0x09 {
                    add(&out, .markup, c, end)
                    textEnd = c
                }
                inline(h, textEnd, &out)
                paraStart = nil
                return
            }
        }

        // Link reference / footnote definition: [label]: destination
        if u[q] == 0x5B, let close = findClosingBracket(q, ce), close + 1 < ce, u[close + 1] == 0x3A {
            add(&out, .markup, q, q + 1)
            add(&out, .linkText, q + 1, close)
            add(&out, .markup, close, close + 1)
            var d = close + 2
            while d < ce, u[d] == 0x20 || u[d] == 0x09 { d += 1 }
            if q + 1 < ce, u[q + 1] == 0x5E {
                inline(d, ce, &out)  // footnote definition: the rest is text
            } else {
                var de = d
                while de < ce, u[de] != 0x20, u[de] != 0x09 { de += 1 }
                add(&out, .linkURL, d, de)
                inline(de, ce, &out)
            }
            paraStart = nil
            return
        }

        inline(q, ce, &out)
        if prefixed {
            paraStart = nil
        } else if paraStart == nil {
            paraStart = i
        }
    }

    private func trimEnd(_ s: Int, _ e: Int) -> Int {
        var p = e
        while p > s, units[p - 1] == 0x20 || units[p - 1] == 0x09 { p -= 1 }
        return p
    }

    private func firstNonBlank(_ s: Int, _ e: Int) -> Int {
        var p = s
        while p < e, units[p] == 0x20 || units[p] == 0x09 { p += 1 }
        return p
    }

    private func setextLevel(_ s: Int, _ e: Int) -> Int? {
        let ch = units[s]
        guard ch == 0x3D || ch == 0x2D else { return nil }
        var p = s
        while p < e, units[p] == ch { p += 1 }
        while p < e, units[p] == 0x20 || units[p] == 0x09 { p += 1 }
        return p == e ? (ch == 0x3D ? 1 : 2) : nil
    }

    /// `---`, `***`, `___`, optionally spaced (`- - -`), three or more.
    private func isHorizontalRule(_ s: Int, _ e: Int) -> Bool {
        let ch = units[s]
        guard ch == 0x2D || ch == 0x2A || ch == 0x5F else { return false }
        var count = 0
        var p = s
        while p < e {
            let c = units[p]
            if c == ch { count += 1 } else if c != 0x20 && c != 0x09 { return false }
            p += 1
        }
        return count >= 3
    }

    private struct ListMarkerInfo {
        var style: ListMarkerStyle
        var markerEnd: Int
        var contentStart: Int
        var taskBox: (start: Int, end: Int, next: Int)?
    }

    private func listMarker(_ s: Int, _ e: Int) -> ListMarkerInfo? {
        let u = units
        var p = s
        var style = ListMarkerStyle.bullet
        let c = u[p]
        if c == 0x2D || c == 0x2B || c == 0x2A {
            p += 1
        } else if c >= 0x30 && c <= 0x39 {
            var digits = 0
            while p < e, u[p] >= 0x30, u[p] <= 0x39 { p += 1; digits += 1 }
            guard digits <= 9, p < e, u[p] == 0x2E || u[p] == 0x29 else { return nil }
            p += 1
            style = .number
        } else {
            return nil
        }
        let markerEnd = p
        guard p == e || u[p] == 0x20 || u[p] == 0x09 else { return nil }
        while p < e, u[p] == 0x20 || u[p] == 0x09 { p += 1 }
        var info = ListMarkerInfo(style: style, markerEnd: markerEnd, contentStart: p, taskBox: nil)
        if p + 2 < e, u[p] == 0x5B, u[p + 1] == 0x20 || u[p + 1] == 0x78 || u[p + 1] == 0x58, u[p + 2] == 0x5D,
           p + 3 == e || u[p + 3] == 0x20 || u[p + 3] == 0x09 {
            var next = p + 3
            while next < e, u[next] == 0x20 || u[next] == 0x09 { next += 1 }
            info.taskBox = (p, p + 3, next)
        }
        return info
    }

    // MARK: - Inline

    private struct Delim {
        var char: UInt16
        var start: Int
        var original: Int
        var count: Int
        var canOpen: Bool
        var canClose: Bool
    }

    private static let httpsPrefix = Array("https://".utf16)
    private static let httpPrefix = Array("http://".utf16)
    private static let wwwPrefix = Array("www.".utf16)

    private func hasPrefix(_ p: Int, _ e: Int, _ prefix: [UInt16]) -> Bool {
        guard p + prefix.count <= e else { return false }
        for k in 0..<prefix.count where units[p + k] != prefix[k] { return false }
        return true
    }

    private func isPunct(_ c: UInt16) -> Bool {
        (c >= 0x21 && c <= 0x2F) || (c >= 0x3A && c <= 0x40) || (c >= 0x5B && c <= 0x60) || (c >= 0x7B && c <= 0x7E)
            || (c >= 0x2010 && c <= 0x2027) || (c >= 0x3001 && c <= 0x3003)
    }

    private func isSpace(_ c: UInt16) -> Bool {
        c == 0x20 || c == 0x09 || c == 0xA0 || (c >= 0x2000 && c <= 0x200A) || c == 0x3000 || c == 0x0A || c == 0x0D
    }

    private func isAlnum(_ c: UInt16) -> Bool {
        (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c > 0x7F
    }

    /// Index of the `]` matching the `[` at `open`, honouring nesting, escapes and code spans.
    private func findClosingBracket(_ open: Int, _ e: Int) -> Int? {
        var depth = 0
        var p = open
        while p < e {
            let c = units[p]
            if c == 0x5C { p += 2; continue }
            if c == 0x60, let end = codeSpanEnd(p, e) { p = end; continue }
            if c == 0x5B { depth += 1 } else if c == 0x5D {
                depth -= 1
                if depth == 0 { return p }
            }
            p += 1
        }
        return nil
    }

    /// If a code span opens at `p`, the index just past its closing backticks.
    private func codeSpanEnd(_ p: Int, _ e: Int) -> Int? {
        var n = 0
        while p + n < e, units[p + n] == 0x60 { n += 1 }
        var q = p + n
        while q < e {
            if units[q] == 0x60 {
                var m = 0
                while q + m < e, units[q + m] == 0x60 { m += 1 }
                if m == n { return q + m }
                q += m
            } else {
                q += 1
            }
        }
        return nil
    }

    /// For `(` at `open`: the matching `)` index, with the destination range.
    private func linkDestination(_ open: Int, _ e: Int) -> (close: Int, dest: NSRange)? {
        var p = open + 1
        while p < e, units[p] == 0x20 || units[p] == 0x09 { p += 1 }
        let destStart = p
        var destEnd = p
        if p < e, units[p] == 0x3C {  // <dest>
            var q = p + 1
            while q < e, units[q] != 0x3E { q += 1 }
            guard q < e else { return nil }
            destEnd = q + 1
            p = q + 1
        } else {
            var depth = 0
            while p < e {
                let c = units[p]
                if c == 0x5C { p += 2; continue }
                if c == 0x20 || c == 0x09 { break }
                if c == 0x28 { depth += 1 } else if c == 0x29 {
                    if depth == 0 { break }
                    depth -= 1
                }
                p += 1
            }
            destEnd = min(p, e)
        }
        // Optional title, then the closing paren.
        var q = destEnd
        var depth = 0
        while q < e {
            let c = units[q]
            if c == 0x5C { q += 2; continue }
            if c == 0x22 || c == 0x27 {
                var r = q + 1
                while r < e, units[r] != c { r += units[r] == 0x5C ? 2 : 1 }
                guard r < e else { return nil }
                q = r + 1
                continue
            }
            if c == 0x28 { depth += 1 } else if c == 0x29 {
                if depth == 0 { return (q, NSRange(location: destStart, length: destEnd - destStart)) }
                depth -= 1
            }
            q += 1
        }
        return nil
    }

    private func inline(_ s: Int, _ e: Int, _ out: inout [HighlightToken]) {
        let u = units
        var delims: [Delim] = []
        var skips: [Int: Int] = [:]
        var i = s
        while i < e {
            if let jump = skips[i] { i = jump; continue }
            let c = u[i]
            switch c {
            case 0x5C:  // backslash escape
                i += (i + 1 < e && isPunct(u[i + 1])) ? 2 : 1
            case 0x60:  // `
                var n = 0
                while i + n < e, u[i + n] == 0x60 { n += 1 }
                if let end = codeSpanEnd(i, e) {
                    add(&out, .inlineCode, i, end)
                    add(&out, .markup, i, i + n)
                    add(&out, .markup, end - n, end)
                    i = end
                } else {
                    i += n
                }
            case 0x21 where i + 1 < e && u[i + 1] == 0x5B:  // ![
                if let next = link(at: i + 1, bang: i, e, &out, &skips) { i = next } else { i += 1 }
            case 0x5B:  // [
                if let next = link(at: i, bang: nil, e, &out, &skips) { i = next } else { i += 1 }
            case 0x3C:  // <
                i = angle(i, e, &out)
            case 0x2A, 0x5F, 0x7E:  // * _ ~
                var n = 0
                while i + n < e, u[i + n] == c { n += 1 }
                let prev: UInt16 = i > s ? u[i - 1] : 0x20
                let next: UInt16 = i + n < e ? u[i + n] : 0x20
                let prevWS = isSpace(prev), nextWS = isSpace(next)
                let prevP = isPunct(prev), nextP = isPunct(next)
                let left = !nextWS && (!nextP || prevWS || prevP)
                let right = !prevWS && (!prevP || nextWS || nextP)
                var d = Delim(char: c, start: i, original: n, count: n, canOpen: false, canClose: false)
                if c == 0x5F {
                    d.canOpen = left && (!right || prevP)
                    d.canClose = right && (!left || nextP)
                } else {
                    d.canOpen = left
                    d.canClose = right
                }
                if c == 0x7E && n != 2 { d.canOpen = false; d.canClose = false }
                if d.canOpen || d.canClose { delims.append(d) }
                i += n
            case 0x68, 0x48, 0x77, 0x57:  // h H w W — bare URLs
                if (i == s || !isAlnum(u[i - 1])), let end = bareURLEnd(i, e) {
                    add(&out, .autolink, i, end)
                    i = end
                } else {
                    i += 1
                }
            default:
                i += 1
            }
        }
        if !delims.isEmpty { matchEmphasis(&delims, &out) }
    }

    private func bareURLEnd(_ p: Int, _ e: Int) -> Int? {
        let lower = units[p] | 0x20
        var prefixLen = 0
        if lower == 0x68 {
            if hasPrefix(p, e, Self.httpsPrefix) { prefixLen = 8 } else if hasPrefix(p, e, Self.httpPrefix) { prefixLen = 7 }
        } else if lower == 0x77, hasPrefix(p, e, Self.wwwPrefix) {
            prefixLen = 4
        }
        guard prefixLen > 0 else { return nil }
        var q = p + prefixLen
        while q < e, !isSpace(units[q]), units[q] != 0x3C, units[q] != 0x3E { q += 1 }
        // Trim trailing punctuation, and unbalanced closing parens.
        while q > p + prefixLen {
            let t = units[q - 1]
            if t == 0x2E || t == 0x2C || t == 0x3A || t == 0x3B || t == 0x21 || t == 0x3F || t == 0x2A || t == 0x5F
                || t == 0x7E || t == 0x22 || t == 0x27 {
                q -= 1
            } else if t == 0x29 {
                var open = 0, close = 0
                for k in p..<q { if units[k] == 0x28 { open += 1 } else if units[k] == 0x29 { close += 1 } }
                if close > open { q -= 1 } else { break }
            } else {
                break
            }
        }
        return q > p + prefixLen ? q : nil
    }

    /// Handles `<…>`: autolink, HTML tag or comment. Returns the index to continue from.
    private func angle(_ i: Int, _ e: Int, _ out: inout [HighlightToken]) -> Int {
        let u = units
        guard i + 1 < e else { return i + 1 }
        let n = u[i + 1]
        if n == 0x21, i + 3 < e, u[i + 2] == 0x2D, u[i + 3] == 0x2D {  // <!--
            var q = i + 4
            while q + 2 < e {
                if u[q] == 0x2D, u[q + 1] == 0x2D, u[q + 2] == 0x3E {
                    add(&out, .htmlTag, i, q + 3)
                    return q + 3
                }
                q += 1
            }
            add(&out, .htmlTag, i, e)  // unterminated on this line
            return e
        }
        let isLetter = (n | 0x20) >= 0x61 && (n | 0x20) <= 0x7A
        guard isLetter || n == 0x2F || n == 0x21 || n == 0x3F else { return i + 1 }
        // Find the closing '>' honouring quoted attribute values.
        var q = i + 1
        var quote: UInt16 = 0
        while q < e {
            let c = u[q]
            if quote != 0 {
                if c == quote { quote = 0 }
            } else if c == 0x22 || c == 0x27 {
                quote = c
            } else if c == 0x3E {
                break
            } else if c == 0x3C {
                return i + 1
            }
            q += 1
        }
        guard q < e else { return i + 1 }
        if isLetter, isAutolinkBody(i + 1, q) {
            add(&out, .autolink, i, q + 1)
            return q + 1
        }
        add(&out, .htmlTag, i, q + 1)
        return q + 1
    }

    private func isAutolinkBody(_ s: Int, _ e: Int) -> Bool {
        var hasAt = false
        var colonAt = -1
        for k in s..<e {
            let c = units[k]
            if c == 0x20 || c == 0x09 { return false }
            if c == 0x40 { hasAt = true }
            if c == 0x3A, colonAt < 0 { colonAt = k }
        }
        if colonAt >= s + 2 {  // scheme of at least 2 chars
            var ok = true
            for k in s..<colonAt {
                let c = units[k]
                if !(isAlnum(c) && c < 0x80) && c != 0x2B && c != 0x2E && c != 0x2D { ok = false; break }
            }
            if ok { return true }
        }
        return hasAt && colonAt < 0 && e - s > 3
    }

    /// Tries to recognise a link, image or reference at `open` (a `[`). On success emits tokens and
    /// returns the index to resume scanning at: just after the `[`, so emphasis inside the text still works.
    private func link(at open: Int, bang: Int?, _ e: Int, _ out: inout [HighlightToken], _ skips: inout [Int: Int]) -> Int? {
        guard let close = findClosingBracket(open, e) else { return nil }
        let u = units
        let isImage = bang != nil
        let start = bang ?? open

        func emitText() {
            if isImage {
                add(&out, .image, start, close + 1)
                add(&out, .markup, start, open + 1)
                add(&out, .markup, close, close + 1)
            } else {
                add(&out, .markup, open, open + 1)
                add(&out, .linkText, open + 1, close)
                add(&out, .markup, close, close + 1)
            }
        }

        if close + 1 < e, u[close + 1] == 0x28, let dest = linkDestination(close + 1, e) {
            emitText()
            add(&out, .markup, close + 1, close + 2)
            add(&out, .linkURL, dest.dest)
            add(&out, .markup, dest.close, dest.close + 1)
            skips[close + 1] = dest.close + 1
            return open + 1
        }
        if close + 1 < e, u[close + 1] == 0x5B, let close2 = findClosingBracket(close + 1, e) {
            emitText()
            add(&out, .markup, close + 1, close + 2)
            if close2 > close + 2 { add(&out, .linkURL, close + 2, close2) } else { add(&out, .linkURL, open + 1, close) }
            add(&out, .markup, close2, close2 + 1)
            skips[close + 1] = close2 + 1
            return open + 1
        }
        if !isImage, close > open + 2, u[open + 1] == 0x5E {  // [^footnote]
            add(&out, .markup, open, open + 1)
            add(&out, .linkText, open + 1, close)
            add(&out, .markup, close, close + 1)
            return close + 1
        }
        return nil
    }

    private func matchEmphasis(_ delims: inout [Delim], _ out: inout [HighlightToken]) {
        var stack: [Int] = []
        for idx in delims.indices {
            if delims[idx].canClose {
                while delims[idx].count > 0 {
                    var found: Int? = nil
                    var k = stack.count - 1
                    while k >= 0 {
                        let o = delims[stack[k]]
                        if o.char == delims[idx].char, o.count > 0 { found = k; break }
                        k -= 1
                    }
                    guard let f = found else { break }
                    let oi = stack[f]
                    let ch = delims[idx].char
                    let use: Int
                    if ch == 0x7E {
                        use = 2
                    } else {
                        use = (delims[oi].count >= 2 && delims[idx].count >= 2) ? 2 : 1
                    }
                    let openMarker = delims[oi].start + delims[oi].count - use
                    let closeMarker = delims[idx].start + (delims[idx].original - delims[idx].count)
                    let kind: HighlightKind = ch == 0x7E ? .strikethrough : (use == 2 ? .strong : .emphasis)
                    add(&out, kind, openMarker, closeMarker + use)
                    add(&out, .markup, openMarker, openMarker + use)
                    add(&out, .markup, closeMarker, closeMarker + use)
                    delims[oi].count -= use
                    delims[idx].count -= use
                    // Drop unmatched openers between, and the opener itself if used up.
                    stack.removeSubrange((delims[oi].count == 0 ? f : f + 1)...)
                }
            }
            if delims[idx].canOpen, delims[idx].count > 0 { stack.append(idx) }
        }
    }
}
