import Foundation

/// A place in the source text: a 0-based line and a UTF-16 column within that line's content.
public struct SourcePoint: Equatable, Hashable, Sendable {
    public var line: Int
    public var column: Int

    public init(line: Int, column: Int) {
        self.line = max(0, line)
        self.column = max(0, column)
    }
}

/// A selection in source coordinates, as exchanged with preview.js to mirror the cursor and selection
/// between the panes in Split view. `start == end` is a caret.
///
/// Points rather than offsets travel between the panes: both sides number lines the same way
/// (`LineIndex`, markdown-it), and a column is clamped to its own line, so a point stays on the right
/// line even if the other side's text is a render behind.
public struct SourceSelection: Equatable, Sendable {
    public var start: SourcePoint
    public var end: SourcePoint

    /// The points are put in order.
    public init(start: SourcePoint, end: SourcePoint) {
        if (end.line, end.column) < (start.line, start.column) {
            self.start = end
            self.end = start
        } else {
            self.start = start
            self.end = end
        }
    }

    public static func caret(_ point: SourcePoint) -> SourceSelection { SourceSelection(start: point, end: point) }

    public var isCaret: Bool { start == end }

    /// The selection covering UTF-16 `range` of the text indexed by `index` (clamped to the text).
    public init(range: NSRange, in index: LineIndex) {
        let lower = min(max(range.location, 0), index.length)
        let upper = min(max(lower + max(range.length, 0), lower), index.length)
        self.init(start: Self.point(of: lower, in: index), end: Self.point(of: upper, in: index))
    }

    /// The UTF-16 range in the text indexed by `index`. Lines past the end clamp to the last line, and
    /// columns past a line's content clamp to its end (never into its line terminator).
    public func range(in index: LineIndex) -> NSRange {
        let a = Self.offset(of: start, in: index)
        let b = max(a, Self.offset(of: end, in: index))
        return NSRange(location: a, length: b - a)
    }

    static func point(of offset: Int, in index: LineIndex) -> SourcePoint {
        let (line, column) = index.position(of: offset)
        // An offset inside a CRLF pair belongs to the line it ends: report the end of the content.
        let width = index.contentEnds[line] - index.lineStarts[line]
        return SourcePoint(line: line, column: min(column, width))
    }

    static func offset(of point: SourcePoint, in index: LineIndex) -> Int {
        let line = min(point.line, index.lineCount - 1)
        let width = index.contentEnds[line] - index.lineStarts[line]
        return index.lineStarts[line] + min(point.column, width)
    }

    // MARK: Messages

    /// Decodes `{type: "selection", start: {line, column}, end: {line, column}}` posted by preview.js.
    public init?(message body: Any) {
        guard let dict = body as? [String: Any], dict["type"] as? String == "selection",
              let start = Self.decodePoint(dict["start"]), let end = Self.decodePoint(dict["end"]) else { return nil }
        self.init(start: start, end: end)
    }

    private static func decodePoint(_ value: Any?) -> SourcePoint? {
        guard let dict = value as? [String: Any],
              let line = (dict["line"] as? NSNumber)?.doubleValue,
              let column = (dict["column"] as? NSNumber)?.doubleValue,
              line.isFinite, column.isFinite, line >= 0, column >= 0,
              line < Double(Int32.max), column < Double(Int32.max) else { return nil }
        return SourcePoint(line: Int(line), column: Int(column))
    }

    /// The argument for `Diptych.mirrorSelection` (passed natively through `callAsyncJavaScript`).
    public var scriptArgument: [String: Any] {
        ["start": ["line": start.line, "column": start.column],
         "end": ["line": end.line, "column": end.column]]
    }
}
