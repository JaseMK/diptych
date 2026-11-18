import Foundation

/// Maps between UTF-16 offsets (what `NSString`/`NSTextView` use) and 0-based line numbers.
///
/// Line terminators are `\n`, `\r\n` and `\r`, matching markdown-it's normalisation. A trailing
/// terminator opens a final empty line, so `"a\n"` has two lines. Built in O(n).
public struct LineIndex: Sendable, Equatable {
    /// Length of the indexed text in UTF-16 code units.
    public let length: Int
    /// UTF-16 offset of the first character of each line. Always non-empty (`[0]` for empty text).
    public let lineStarts: [Int]
    /// UTF-16 offset of the end of each line's content, i.e. before its terminator.
    public let contentEnds: [Int]

    public init(_ text: String) {
        self.init(utf16: Array(text.utf16))
    }

    public init(utf16 units: [UInt16]) {
        self = units.withUnsafeBufferPointer { LineIndex(buffer: $0) }
    }

    public init(buffer units: UnsafeBufferPointer<UInt16>) {
        let n = units.count
        var starts: [Int] = [0]
        var ends: [Int] = []
        starts.reserveCapacity(n / 40 + 16)
        ends.reserveCapacity(n / 40 + 16)
        var i = 0
        while i < n {
            let c = units[i]
            if c == 0x0A {
                ends.append(i)
                starts.append(i + 1)
            } else if c == 0x0D {
                ends.append(i)
                if i + 1 < n && units[i + 1] == 0x0A { i += 1 }
                starts.append(i + 1)
            }
            i += 1
        }
        ends.append(n)
        self.length = n
        self.lineStarts = starts
        self.contentEnds = ends
    }

    public var lineCount: Int { lineStarts.count }

    /// The 0-based line containing `offset` (clamped to `0...length`). An offset between the `\r` and
    /// `\n` of a CRLF pair belongs to the line that CRLF terminates.
    public func line(containing offset: Int) -> Int {
        let o = min(max(offset, 0), length)
        var lo = 0
        var hi = lineStarts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lineStarts[mid] <= o { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// Line number and UTF-16 column of `offset`.
    public func position(of offset: Int) -> (line: Int, column: Int) {
        let l = line(containing: offset)
        return (l, min(max(offset, 0), length) - lineStarts[l])
    }

    /// The full range of a line including its terminator. `line` is clamped to a valid line.
    public func range(ofLine line: Int) -> NSRange {
        let l = min(max(line, 0), lineCount - 1)
        let start = lineStarts[l]
        let end = l + 1 < lineCount ? lineStarts[l + 1] : length
        return NSRange(location: start, length: end - start)
    }

    /// The range of a line's content, excluding its terminator.
    public func contentRange(ofLine line: Int) -> NSRange {
        let l = min(max(line, 0), lineCount - 1)
        return NSRange(location: lineStarts[l], length: contentEnds[l] - lineStarts[l])
    }

    /// The range of whole lines `lines` (clamped), including terminators.
    public func range(ofLines lines: Range<Int>) -> NSRange {
        guard !lines.isEmpty else { return NSRange(location: length, length: 0) }
        let a = range(ofLine: lines.lowerBound)
        let b = range(ofLine: lines.upperBound - 1)
        return NSRange(location: a.location, length: b.location + b.length - a.location)
    }
}
