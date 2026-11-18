import Foundation

/// Pure logic for ⌥⌘1–6 (heading level) and ⌥⌘0 (paragraph).
public enum HeadingEditing {
    /// Sets the ATX heading level (1...6) of every line touched by `selection`, replacing any existing
    /// level, or removes the heading marker (level 0). Lines inside fenced code or front matter are left
    /// alone, as are blank lines when several lines are selected. Returns nil when nothing changes.
    ///
    /// The selection is preserved: a position inside the old marker moves to the end of the new marker.
    public static func setLevel(_ level: Int, in text: String, selection: NSRange) -> TextEdit? {
        let level = min(max(level, 0), 6)
        let analysis = MarkdownAnalysis(text: text)
        let index = analysis.lineIndex
        let units = analysis.units
        let n = units.count
        let sel = NSRange(location: min(max(selection.location, 0), n),
                          length: min(max(selection.length, 0), n - min(max(selection.location, 0), n)))

        let firstLine = index.line(containing: sel.location)
        var lastLine = index.line(containing: NSMaxRange(sel))
        if sel.length > 0, lastLine > firstLine, NSMaxRange(sel) == index.lineStarts[lastLine] { lastLine -= 1 }
        let multiple = lastLine > firstLine

        struct Change {
            var start: Int
            var contentEnd: Int
            var oldHead: Int      // UTF-16 units at the line start that were replaced
            var newHead: Int      // UTF-16 length of what replaced them
            var delta: Int        // total change in line length
            var newLength: Int    // new content length
        }
        var changes: [Change] = []
        var pieces: [String] = []
        var changed = false

        for line in firstLine...lastLine {
            let range = index.contentRange(ofLine: line)
            let lineUnits = Array(units[range.location..<NSMaxRange(range)])
            var newText = String(decoding: lineUnits, as: UTF16.self)
            var oldHead = 0, newHead = 0
            let skip = analysis.lineStates[line] != .normal
                || (multiple && lineUnits.allSatisfy { $0 == 0x20 || $0 == 0x09 })
            if !skip {
                let parsed = parseATX(lineUnits)
                let prefix = level == 0 ? "" : String(repeating: "#", count: level) + " "
                if let parsed {
                    oldHead = parsed.headEnd
                    if parsed.level != level || parsed.closingStart != nil {
                        let contentEnd = parsed.closingStart ?? lineUnits.count
                        newText = prefix + String(decoding: lineUnits[parsed.headEnd..<contentEnd], as: UTF16.self)
                        newHead = prefix.utf16.count
                    } else {
                        newHead = oldHead
                    }
                } else if level > 0 {
                    // A plain line: drop its leading whitespace, then add the marker. Blank lines get an
                    // empty heading.
                    var lead = 0
                    while lead < lineUnits.count, lineUnits[lead] == 0x20 || lineUnits[lead] == 0x09 { lead += 1 }
                    let all = lead == lineUnits.count
                    oldHead = all ? lineUnits.count : lead
                    newText = all ? prefix : prefix + String(decoding: lineUnits[lead...], as: UTF16.self)
                    newHead = prefix.utf16.count
                }
            }
            if newText != String(decoding: lineUnits, as: UTF16.self) { changed = true }
            pieces.append(newText)
            changes.append(Change(start: range.location, contentEnd: NSMaxRange(range), oldHead: oldHead,
                                  newHead: newHead, delta: newText.utf16.count - lineUnits.count,
                                  newLength: newText.utf16.count))
        }
        guard changed else { return nil }

        // Re-join with the original line terminators.
        var replacement = ""
        for (i, line) in (firstLine...lastLine).enumerated() {
            replacement += pieces[i]
            if line < lastLine {
                let terminator = NSRange(location: index.contentEnds[line], length: index.lineStarts[line + 1] - index.contentEnds[line])
                replacement += String(decoding: units[terminator.location..<NSMaxRange(terminator)], as: UTF16.self)
            }
        }
        let editStart = changes[0].start
        let editEnd = changes[changes.count - 1].contentEnd

        func map(_ p: Int, isStart: Bool) -> Int {
            var shift = 0
            for c in changes {
                if p < c.start { break }
                if p <= c.contentEnd {
                    let rel = p - c.start
                    if rel <= c.oldHead {
                        return c.start + shift + (isStart && rel == 0 ? 0 : c.newHead)
                    }
                    return c.start + shift + min(rel - c.oldHead + c.newHead, c.newLength)
                }
                shift += c.delta
            }
            return p + shift
        }
        let a = map(sel.location, isStart: sel.length > 0)
        let b = sel.length == 0 ? a : map(NSMaxRange(sel), isStart: false)
        return TextEdit(range: NSRange(location: editStart, length: editEnd - editStart), replacement: replacement,
                        selection: NSRange(location: a, length: max(0, b - a)))
    }

    /// The heading level of a line, or 0 when it is not an ATX heading.
    public static func level(ofLine line: String) -> Int {
        parseATX(Array(line.utf16))?.level ?? 0
    }

    struct ATX {
        var level: Int
        /// Offset of the first content unit (after leading spaces, hashes and the gap).
        var headEnd: Int
        /// Offset where an optional closing `#` sequence (and the whitespace before it) starts.
        var closingStart: Int?
    }

    /// Parses `   ## text ##`; nil for anything that is not an ATX heading (more than three leading
    /// spaces, more than six hashes, no space after the hashes).
    static func parseATX(_ u: [UInt16]) -> ATX? {
        let n = u.count
        var p = 0
        while p < n, u[p] == 0x20 { p += 1 }
        guard p <= 3 else { return nil }
        var h = 0
        while p + h < n, u[p + h] == 0x23 { h += 1 }
        guard h >= 1, h <= 6 else { return nil }
        var q = p + h
        guard q == n || u[q] == 0x20 || u[q] == 0x09 else { return nil }
        while q < n, u[q] == 0x20 || u[q] == 0x09 { q += 1 }
        let headEnd = q

        // Optional closing sequence: hashes at the end, preceded by whitespace (or the start of content).
        var e = n
        while e > headEnd, u[e - 1] == 0x20 || u[e - 1] == 0x09 { e -= 1 }
        var hashStart = e
        while hashStart > headEnd, u[hashStart - 1] == 0x23 { hashStart -= 1 }
        var closing: Int? = nil
        if hashStart < e, hashStart == headEnd || u[hashStart - 1] == 0x20 || u[hashStart - 1] == 0x09 {
            var c = hashStart
            while c > headEnd, u[c - 1] == 0x20 || u[c - 1] == 0x09 { c -= 1 }
            closing = c
        }
        return ATX(level: h, headEnd: headEnd, closingStart: closing)
    }
}
