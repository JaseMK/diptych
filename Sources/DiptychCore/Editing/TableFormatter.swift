import Foundation

/// Pure logic for Format ▸ Tidy Table: re-aligns a GFM pipe table around the cursor.
///
/// - Cells are padded so the pipes line up; the delimiter row keeps its alignment markers
///   (`:--` left, `:-:` centre, `--:` right) and every column is at least three characters wide.
/// - A pipe splits cells unless it is escaped (`\|`) or inside an inline code span.
/// - Width is measured in terminal columns: East Asian wide characters and emoji count as two,
///   combining marks and zero-width characters as zero.
/// - Rows with fewer cells are padded with empty ones. Rows with more cells than the header widen the
///   table (an empty header cell and a `---` column are added) rather than losing their content.
public enum TableFormatter {
    /// Formats the table containing `cursor` (a UTF-16 offset). Returns nil when the cursor is not in a
    /// table. When the table is already tidy the edit replaces the text with an identical string; the
    /// returned selection keeps the cursor in the same cell either way.
    public static func tidy(text: String, cursor: Int) -> TextEdit? {
        let analysis = MarkdownAnalysis(text: text)
        let index = analysis.lineIndex
        let units = analysis.units
        let cursor = min(max(cursor, 0), units.count)
        let cursorLine = index.line(containing: cursor)

        func lineUnits(_ l: Int) -> [UInt16] {
            let r = index.contentRange(ofLine: l)
            return Array(units[r.location..<NSMaxRange(r)])
        }
        guard let located = locate(in: analysis, line: cursorLine) else { return nil }
        let headerLine = located.headerLine, runEnd = located.lastLine
        let leading = String(decoding: lineUnits(headerLine).prefix { $0 == 0x20 }, as: UTF16.self)

        let rows = (headerLine...runEnd).map { parseRow(lineUnits($0)) }
        let columns = max(rows.map(\.cells.count).max() ?? 0, 1)

        // Alignment from the delimiter row.
        enum Align { case none, left, center, right }
        var aligns = [Align](repeating: .none, count: columns)
        let delimiter = rows[1]
        for (i, c) in delimiter.cells.enumerated() {
            let cell = Array(delimiter.units[c.contentStart..<c.contentEnd])
            let l = cell.first == 0x3A, r = cell.last == 0x3A
            aligns[i] = l && r ? .center : l ? .left : r ? .right : .none
        }

        // Cell text and column widths (the delimiter row does not count).
        var texts: [[String]] = []
        var widths = [Int](repeating: 3, count: columns)
        for (r, row) in rows.enumerated() {
            var t: [String] = []
            for c in 0..<columns {
                if c < row.cells.count, r != 1 {
                    let cell = row.cells[c]
                    t.append(String(decoding: row.units[cell.contentStart..<cell.contentEnd], as: UTF16.self))
                } else {
                    t.append("")
                }
                if r != 1 { widths[c] = max(widths[c], displayWidth(t[c])) }
            }
            texts.append(t)
        }

        // Build the new rows, remembering where each cell's content starts.
        var newRows: [String] = []
        var contentStarts: [[Int]] = []
        for r in 0..<rows.count {
            var line = leading + "|"
            var starts: [Int] = []
            for c in 0..<columns {
                line += " "
                let w = widths[c]
                if r == 1 {
                    starts.append(line.utf16.count)
                    switch aligns[c] {
                    case .none: line += String(repeating: "-", count: w)
                    case .left: line += ":" + String(repeating: "-", count: w - 1)
                    case .right: line += String(repeating: "-", count: w - 1) + ":"
                    case .center: line += ":" + String(repeating: "-", count: w - 2) + ":"
                    }
                } else {
                    let text = texts[r][c]
                    let pad = max(0, w - displayWidth(text))
                    let left: Int
                    switch aligns[c] {
                    case .right: left = pad
                    case .center: left = pad / 2
                    default: left = 0
                    }
                    line += String(repeating: " ", count: left)
                    starts.append(line.utf16.count)
                    line += text + String(repeating: " ", count: pad - left)
                }
                line += " |"
            }
            newRows.append(line)
            contentStarts.append(starts)
        }

        // Re-join with the original terminators.
        var replacement = ""
        var rowOffsets: [Int] = []
        for (i, line) in (headerLine...runEnd).enumerated() {
            rowOffsets.append(replacement.utf16.count)
            replacement += newRows[i]
            if line < runEnd {
                let a = index.contentEnds[line], b = index.lineStarts[line + 1]
                replacement += String(decoding: units[a..<b], as: UTF16.self)
            }
        }
        let editStart = index.lineStarts[headerLine]
        let editEnd = index.contentEnds[runEnd]

        // Keep the cursor in the same cell, at the same offset in its text.
        let r = cursorLine - headerLine
        let row = rows[r]
        let col = cursor - index.lineStarts[cursorLine]
        var cellIndex = 0
        var offset = 0
        if !row.cells.isEmpty {
            cellIndex = row.cells.count - 1
            for (i, c) in row.cells.enumerated() where col <= c.rawEnd {
                cellIndex = i
                break
            }
            let c = row.cells[cellIndex]
            offset = min(max(col - c.contentStart, 0), c.contentEnd - c.contentStart)
        }
        cellIndex = min(cellIndex, columns - 1)
        var newOffset = rowOffsets[r] + contentStarts[r][cellIndex] + offset
        if r == 1 {
            // Stay within the dashes of the delimiter cell.
            newOffset = rowOffsets[r] + contentStarts[r][cellIndex] + min(offset, widths[cellIndex])
        } else {
            let limit = rowOffsets[r] + contentStarts[r][cellIndex] + texts[r][cellIndex].utf16.count
            newOffset = min(newOffset, limit)
        }
        return TextEdit(range: NSRange(location: editStart, length: editEnd - editStart), replacement: replacement,
                        selection: NSRange(location: editStart + newOffset, length: 0))
    }

    // MARK: - Locating

    /// The lines of a table: its header, delimiter row (`headerLine + 1`) and body rows, up to `lastLine`.
    struct Located: Equatable {
        var headerLine: Int
        var lastLine: Int
    }

    /// The table containing `line`, or nil when that line is not in one (or is above the header).
    static func locate(in analysis: MarkdownAnalysis, line cursorLine: Int) -> Located? {
        let index = analysis.lineIndex
        let units = analysis.units
        func lineUnits(_ l: Int) -> [UInt16] {
            let r = index.contentRange(ofLine: l)
            return Array(units[r.location..<NSMaxRange(r)])
        }
        func isCandidate(_ l: Int) -> Bool {
            guard analysis.lineStates[l] == .normal else { return false }
            let u = lineUnits(l)
            guard let f = u.firstIndex(where: { $0 != 0x20 && $0 != 0x09 }), u[f] != 0x3E else { return false }
            guard !separators(in: u).isEmpty else { return false }
            // A list item, heading or fence starts a new block, which ends a table even if it holds a pipe.
            let row = parseRow(u)
            return isDelimiterRow(row.units, row.cells) || !startsOtherBlock(Array(u[f...]))
        }
        guard cursorLine >= 0, cursorLine < index.lineCount, isCandidate(cursorLine) else { return nil }
        var runStart = cursorLine
        while runStart > 0, isCandidate(runStart - 1) { runStart -= 1 }
        var runEnd = cursorLine
        while runEnd + 1 < index.lineCount, isCandidate(runEnd + 1) { runEnd += 1 }

        // The header is the line above the first delimiter row with a matching cell count.
        var header: Int? = nil
        var l = runStart + 1
        while l <= runEnd {
            let d = parseRow(lineUnits(l))
            if isDelimiterRow(d.units, d.cells), parseRow(lineUnits(l - 1)).cells.count == d.cells.count {
                header = l - 1
                break
            }
            l += 1
        }
        guard let headerLine = header, cursorLine >= headerLine else { return nil }
        let indent = lineUnits(headerLine).prefix(while: { $0 == 0x20 || $0 == 0x09 })
        guard indent.count <= 3, !indent.contains(0x09) else { return nil }
        return Located(headerLine: headerLine, lastLine: runEnd)
    }

    /// Whether a line (from its first non-space character) opens a list item, heading or code fence.
    static func startsOtherBlock(_ u: [UInt16]) -> Bool {
        guard let first = u.first else { return false }
        func spaceOrEnd(_ i: Int) -> Bool { i >= u.count || u[i] == 0x20 || u[i] == 0x09 }
        switch first {
        case 0x2D, 0x2A, 0x2B:                    // - * +
            return spaceOrEnd(1)
        case 0x23:                                // #
            let hashes = u.prefix(while: { $0 == 0x23 }).count
            return hashes <= 6 && spaceOrEnd(hashes)
        case 0x60, 0x7E:                          // ``` ~~~
            return u.prefix(while: { $0 == first }).count >= 3
        case 0x30...0x39:                         // 1. 1)
            let digits = u.prefix(while: { (0x30...0x39).contains($0) }).count
            return digits <= 9 && digits < u.count && (u[digits] == 0x2E || u[digits] == 0x29) && spaceOrEnd(digits + 1)
        default:
            return false
        }
    }

    // MARK: - Parsing

    struct Cell {
        /// Offsets in the line's units: the raw span between two pipes, and the trimmed content inside it.
        var rawStart: Int, rawEnd: Int
        var contentStart: Int, contentEnd: Int
    }
    struct Row {
        var units: [UInt16]
        var cells: [Cell]
    }

    /// Offsets of the pipes that separate cells: every pipe that is not escaped with `\`. As in GFM (and
    /// the preview's markdown-it), a pipe inside a code span still splits the cell unless it is escaped.
    static func separators(in u: [UInt16]) -> [Int] {
        var result: [Int] = []
        var i = 0
        while i < u.count {
            if u[i] == 0x5C { i += 2; continue }
            if u[i] == 0x7C { result.append(i) }
            i += 1
        }
        return result
    }

    static func parseRow(_ u: [UInt16]) -> Row {
        var seps = separators(in: u)
        let n = u.count
        guard let first = u.firstIndex(where: { $0 != 0x20 && $0 != 0x09 }),
              let last = u.lastIndex(where: { $0 != 0x20 && $0 != 0x09 }) else { return Row(units: u, cells: []) }
        var cellStart = 0
        if seps.first == first {
            cellStart = first + 1
            seps.removeFirst()
        }
        var boundaries = seps
        var endsWithPipe = false
        if let l = seps.last, l == last { endsWithPipe = true }
        if !endsWithPipe { boundaries.append(n) }
        var cells: [Cell] = []
        for end in boundaries {
            var a = cellStart, b = end
            while a < b, u[a] == 0x20 || u[a] == 0x09 { a += 1 }
            while b > a, u[b - 1] == 0x20 || u[b - 1] == 0x09 { b -= 1 }
            cells.append(Cell(rawStart: cellStart, rawEnd: end, contentStart: a, contentEnd: b))
            cellStart = end + 1
        }
        return Row(units: u, cells: cells)
    }

    /// Every cell is `:?-+:?`.
    static func isDelimiterRow(_ u: [UInt16], _ cells: [Cell]) -> Bool {
        guard !cells.isEmpty else { return false }
        for c in cells {
            var p = c.contentStart
            let e = c.contentEnd
            if p < e, u[p] == 0x3A { p += 1 }
            var dashes = 0
            while p < e, u[p] == 0x2D { p += 1; dashes += 1 }
            if p < e, u[p] == 0x3A { p += 1 }
            if dashes == 0 || p != e { return false }
        }
        return true
    }

    // MARK: - Width

    /// Display width in terminal columns.
    public static func displayWidth(_ s: String) -> Int {
        var w = 0
        for scalar in s.unicodeScalars { w += width(of: scalar) }
        return w
    }

    static func width(of scalar: Unicode.Scalar) -> Int {
        let v = scalar.value
        if v < 0x300 { return v < 0x20 || (v >= 0x7F && v < 0xA0) ? 0 : 1 }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        if v == 0x200B || (v >= 0xFE00 && v <= 0xFE0F) || (v >= 0xE0100 && v <= 0xE01EF) { return 0 }
        if scalar.properties.isEmojiPresentation { return 2 }
        switch v {
        case 0x1100...0x115F, 0x231A...0x231B, 0x2329...0x232A, 0x23E9...0x23EC, 0x2E80...0x303E,
             0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF, 0xA960...0xA97F,
             0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x1FA70...0x1FAFF, 0x20000...0x3FFFD:
            return 2
        default:
            return 1
        }
    }
}
