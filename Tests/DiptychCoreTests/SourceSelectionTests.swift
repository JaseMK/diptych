import Foundation
import Testing
@testable import DiptychCore

// Selection mirroring between the panes: editor ranges <-> source points (the JS side maps points to the
// rendered page; see Tests/js/selection.test.js).

private func p(_ line: Int, _ column: Int) -> SourcePoint { SourcePoint(line: line, column: column) }

@Test func sourceSelectionFromCaretAndRange() {
    let idx = LineIndex("# Title\n\nHello **bold** world\n")
    let caret = SourceSelection(range: NSRange(location: 3, length: 0), in: idx)
    #expect(caret == .caret(p(0, 3)))
    #expect(caret.isCaret)
    // "bold" on line 2 (starts at offset 9): columns 8..<12.
    let word = SourceSelection(range: NSRange(location: 17, length: 4), in: idx)
    #expect(word.start == p(2, 8))
    #expect(word.end == p(2, 12))
    #expect(!word.isCaret)
    // A selection across lines, ending at the start of the empty last line.
    let span = SourceSelection(range: NSRange(location: 2, length: 28), in: idx)
    #expect(span.start == p(0, 2))
    #expect(span.end == p(3, 0))
}

@Test func sourceSelectionRoundTripsEveryRange() {
    for text in ["", "a", "ab\ncd\n\nef", "x\r\ny\r\n", "one\rtwo", "é🙂\nñ"] {
        let idx = LineIndex(text)
        let n = (text as NSString).length
        for a in 0...n {
            for b in a...n {
                let range = NSRange(location: a, length: b - a)
                let back = SourceSelection(range: range, in: idx).range(in: idx)
                // Offsets between the \r and \n of a CRLF move to the end of the line's content.
                let units = Array(text.utf16)
                func settle(_ o: Int) -> Int { o > 0 && o < n && units[o - 1] == 0x0D && units[o] == 0x0A ? o - 1 : o }
                #expect(back == NSRange(location: settle(a), length: settle(b) - settle(a)), "\(text.debugDescription) \(range)")
            }
        }
    }
}

@Test func sourceSelectionClampsToTheText() {
    let idx = LineIndex("short\nlonger line\n")
    // A column past the line's content stops at its end, before the terminator.
    #expect(SourceSelection.caret(p(0, 99)).range(in: idx) == NSRange(location: 5, length: 0))
    // A line past the end clamps to the last (empty) line.
    #expect(SourceSelection.caret(p(40, 3)).range(in: idx) == NSRange(location: 18, length: 0))
    // CRLF: the end of line 0's content is before the \r.
    let crlf = LineIndex("ab\r\ncd")
    #expect(SourceSelection(start: p(0, 1), end: p(0, 9)).range(in: crlf) == NSRange(location: 1, length: 1))
    #expect(SourceSelection(range: NSRange(location: 3, length: 0), in: crlf) == .caret(p(0, 2)))
    // Ranges outside the text are clamped too.
    #expect(SourceSelection(range: NSRange(location: 50, length: 10), in: crlf) == .caret(p(1, 2)))
}

@Test func sourceSelectionOrdersItsPoints() {
    let s = SourceSelection(start: p(3, 1), end: p(1, 7))
    #expect(s.start == p(1, 7))
    #expect(s.end == p(3, 1))
    let sameLine = SourceSelection(start: p(2, 9), end: p(2, 4))
    #expect(sameLine.start == p(2, 4))
    #expect(SourcePoint(line: -2, column: -1) == p(0, 0))
}

@Test func sourceSelectionDecodesPageMessages() {
    let body: [String: Any] = ["type": "selection",
                               "start": ["line": NSNumber(value: 4), "column": NSNumber(value: 2)],
                               "end": ["line": NSNumber(value: 4), "column": NSNumber(value: 9)]]
    #expect(SourceSelection(message: body) == SourceSelection(start: p(4, 2), end: p(4, 9)))
    // Reversed points are put in order.
    let reversed: [String: Any] = ["type": "selection", "start": ["line": 5, "column": 0], "end": ["line": 1, "column": 3]]
    #expect(SourceSelection(message: reversed) == SourceSelection(start: p(1, 3), end: p(5, 0)))

    #expect(SourceSelection(message: ["type": "scroll", "line": 3]) == nil)
    #expect(SourceSelection(message: ["type": "selection", "start": ["line": 1, "column": 0]]) == nil)
    #expect(SourceSelection(message: ["type": "selection", "start": ["line": -1, "column": 0], "end": ["line": 1, "column": 0]]) == nil)
    #expect(SourceSelection(message: ["type": "selection", "start": ["line": Double.nan, "column": 0], "end": ["line": 1, "column": 0]]) == nil)
    #expect(SourceSelection(message: ["type": "selection", "start": ["line": "1", "column": 0], "end": ["line": 1, "column": 0]]) == nil)
    #expect(SourceSelection(message: "selection") == nil)
}

@Test func sourceSelectionScriptArgument() {
    let arg = SourceSelection(start: p(2, 8), end: p(3, 1)).scriptArgument
    #expect((arg["start"] as? [String: Int]) == ["line": 2, "column": 8])
    #expect((arg["end"] as? [String: Int]) == ["line": 3, "column": 1])
}
