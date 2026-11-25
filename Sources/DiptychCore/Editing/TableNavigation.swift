import Foundation

/// Pure logic for Tab / Shift-Tab / Return inside a GFM pipe table.
///
/// - Tab moves to the next cell and selects its text (an empty cell gets the cursor after one space).
///   From the last cell of a row it goes to the first cell of the next row, skipping the delimiter row.
///   From the last cell of the last row it adds a new empty row and goes to its first cell.
/// - Shift-Tab moves to the previous cell and stops at the first cell of the header.
/// - Return adds an empty row below the current one (from the header or delimiter row it goes to the first
///   body row, adding one if there is none). Return on an empty last row removes that row and leaves the
///   table, leaving an empty line, as Return on an empty list item does.
///
/// Every move first re-tidies the table (`TableFormatter`), so columns stay aligned as cells grow; the
/// result is a single edit. When nothing in the text changes, the result is just a new selection.
///
/// Cells are split the way `TableFormatter` splits them: on every pipe that is not escaped with `\`.
/// Tables are found by `TableFormatter.locate`, so fenced code and block quotes are never treated as tables.
public enum TableNavigation {
    public enum Action: Sendable, Equatable {
        /// Only the selection moves.
        case select(NSRange)
        /// Replace text and set the selection (in the coordinates of the edited text).
        case edit(TextEdit)
    }

    /// Tab (`backward: false`) or Shift-Tab. Nil when the selection is not inside one line of a table (the
    /// caller then falls back to its normal Tab behaviour).
    public static func tab(in text: String, selection: NSRange, backward: Bool) -> Action? {
        guard let ctx = Context(text: text, selection: selection) else { return nil }
        let r = ctx.row, columns = ctx.columns, last = ctx.rows.count - 1
        var destination: (row: Int, cell: Int)
        var blankAfter: Int? = nil
        if backward {
            let c = ctx.startCell
            if r == 1 {
                destination = (0, min(c, columns - 1))
            } else if c > 0 {
                destination = (r, c - 1)
            } else if r == 0 {
                destination = (0, 0)
            } else {
                destination = (r == 2 ? 0 : r - 1, columns - 1)
            }
        } else {
            let c = ctx.endCell
            if r == 1 {
                destination = (2, 0)
            } else if c + 1 < columns {
                destination = (r, c + 1)
            } else {
                destination = (r == 0 ? 2 : r + 1, 0)
            }
            if destination.row > last {
                blankAfter = last
                destination = (last + 1, 0)
            }
        }
        return finish(ctx, blankAfter: blankAfter, destination: destination)
    }

    /// Return. Nil when the selection is not inside one line of a table (a selection spanning lines
    /// included), so the caller inserts a normal newline.
    public static func returnKey(in text: String, selection: NSRange) -> Action? {
        // At the start of a row (before its first non-space character) Return opens a line above the
        // row as usual, so a table at the top of a document can still be pushed down.
        if selection.length == 0 {
            let ns = text as NSString
            let lineStart = ns.lineRange(for: NSRange(location: min(selection.location, ns.length), length: 0)).location
            let before = ns.substring(with: NSRange(location: lineStart, length: min(selection.location, ns.length) - lineStart))
            if before.allSatisfy({ $0 == " " || $0 == "\t" }) { return nil }
        }
        guard let ctx = Context(text: text, selection: selection) else { return nil }
        let r = ctx.row, last = ctx.rows.count - 1
        if r >= 2, r == last, ctx.rows[r].cells.allSatisfy({ $0.contentStart == $0.contentEnd }) {
            let range = ctx.analysis.lineIndex.contentRange(ofLine: ctx.located.headerLine + r)
            return .edit(TextEdit(range: range, replacement: "", selection: NSRange(location: range.location, length: 0)))
        }
        if r <= 1 {
            // Header or delimiter row: the first body row, which is added when there is none.
            return finish(ctx, blankAfter: last < 2 ? 1 : nil, destination: (2, 0))
        }
        return finish(ctx, blankAfter: r, destination: (r + 1, 0))
    }

    // MARK: - Where the selection is

    private struct Context {
        let text: String
        let analysis: MarkdownAnalysis
        let located: TableFormatter.Located
        /// Header, delimiter and body rows.
        let rows: [TableFormatter.Row]
        /// Row of the selection, counted from the header (1 is the delimiter row).
        let row: Int
        /// Cells containing the start and the end of the selection.
        let startCell: Int
        let endCell: Int

        var columns: Int { max(rows.map { $0.cells.count }.max() ?? 0, 1) }

        init?(text: String, selection: NSRange) {
            let analysis = MarkdownAnalysis(text: text)
            let index = analysis.lineIndex
            let n = analysis.units.count
            let start = min(max(selection.location, 0), n)
            let end = min(max(NSMaxRange(selection), start), n)
            let line = index.line(containing: start)
            guard index.line(containing: end) == line,
                  let located = TableFormatter.locate(in: analysis, line: line) else { return nil }
            let rows = (located.headerLine...located.lastLine).map { l -> TableFormatter.Row in
                let r = index.contentRange(ofLine: l)
                return TableFormatter.parseRow(Array(analysis.units[r.location..<NSMaxRange(r)]))
            }
            let row = line - located.headerLine
            let lineStart = index.lineStarts[line]
            func cell(at offset: Int) -> Int {
                let cells = rows[row].cells
                guard !cells.isEmpty else { return 0 }
                let col = offset - lineStart
                return cells.firstIndex(where: { col <= $0.rawEnd }) ?? cells.count - 1
            }
            self.text = text
            self.analysis = analysis
            self.located = located
            self.rows = rows
            self.row = row
            self.startCell = cell(at: start)
            self.endCell = cell(at: end)
        }
    }

    // MARK: - Building the result

    /// Tidies the table, optionally adds an empty row after row `blankAfter`, and puts the selection on the
    /// cell (`destination`, counted from the header) of the result.
    private static func finish(_ ctx: Context, blankAfter: Int?, destination: (row: Int, cell: Int)) -> Action? {
        let index = ctx.analysis.lineIndex
        let tableStart = index.lineStarts[ctx.located.headerLine]
        let tableEnd = index.contentEnds[ctx.located.lastLine]
        let range = NSRange(location: tableStart, length: tableEnd - tableStart)
        let original = (ctx.text as NSString).substring(with: range)
        guard let tidy = TableFormatter.tidy(text: ctx.text, cursor: tableStart), tidy.range == range else { return nil }

        let sub = LineIndex(tidy.replacement)
        let units = Array(tidy.replacement.utf16)
        var lines: [[UInt16]] = (0..<sub.lineCount).map {
            let r = sub.contentRange(ofLine: $0)
            return Array(units[r.location..<NSMaxRange(r)])
        }
        var seps: [[UInt16]] = (0..<(sub.lineCount - 1)).map { Array(units[sub.contentEnds[$0]..<sub.lineStarts[$0 + 1]]) }
        guard lines.count >= 2 else { return nil }

        if let k = blankAfter {
            var blank = Array(lines[0].prefix { $0 == 0x20 }) + [0x7C]
            for cell in TableFormatter.parseRow(lines[1]).cells {
                blank += [UInt16](repeating: 0x20, count: cell.rawEnd - cell.rawStart) + [0x7C]
            }
            lines.insert(blank, at: k + 1)
            seps.insert(seps.isEmpty ? [0x0A] : seps[min(k, seps.count - 1)], at: min(k, seps.count))
        }

        var all: [UInt16] = []
        var lineOffsets: [Int] = []
        for (i, line) in lines.enumerated() {
            lineOffsets.append(all.count)
            all += line
            if i < seps.count { all += seps[i] }
        }
        let replacement = String(decoding: all, as: UTF16.self)

        let target = TableFormatter.parseRow(lines[destination.row])
        guard !target.cells.isEmpty else { return nil }
        let cell = target.cells[min(destination.cell, target.cells.count - 1)]
        let selection: NSRange
        if cell.contentStart < cell.contentEnd {
            selection = NSRange(location: tableStart + lineOffsets[destination.row] + cell.contentStart,
                                length: cell.contentEnd - cell.contentStart)
        } else {
            selection = NSRange(location: tableStart + lineOffsets[destination.row] + min(cell.rawStart + 1, cell.rawEnd), length: 0)
        }
        if replacement == original { return .select(selection) }
        return .edit(TextEdit(range: range, replacement: replacement, selection: selection))
    }
}
