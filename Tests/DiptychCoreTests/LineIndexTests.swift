import Foundation
import Testing
@testable import DiptychCore

@Test func lineIndexEmptyText() {
    let idx = LineIndex("")
    #expect(idx.lineCount == 1)
    #expect(idx.line(containing: 0) == 0)
    #expect(idx.range(ofLine: 0) == NSRange(location: 0, length: 0))
    #expect(idx.contentRange(ofLine: 0) == NSRange(location: 0, length: 0))
}

@Test func lineIndexBasicLF() {
    let idx = LineIndex("ab\ncde\nf")
    #expect(idx.lineCount == 3)
    #expect(idx.lineStarts == [0, 3, 7])
    #expect(idx.range(ofLine: 1) == NSRange(location: 3, length: 4))
    #expect(idx.contentRange(ofLine: 1) == NSRange(location: 3, length: 3))
    #expect(idx.contentRange(ofLine: 2) == NSRange(location: 7, length: 1))
    #expect(idx.line(containing: 0) == 0)
    #expect(idx.line(containing: 2) == 0)  // the \n belongs to line 0
    #expect(idx.line(containing: 3) == 1)
    #expect(idx.line(containing: 7) == 2)
    #expect(idx.line(containing: 8) == 2)  // end of text
    #expect(idx.line(containing: 999) == 2)
    #expect(idx.line(containing: -5) == 0)
}

@Test func lineIndexTrailingNewlineOpensEmptyLine() {
    let idx = LineIndex("a\n")
    #expect(idx.lineCount == 2)
    #expect(idx.line(containing: 2) == 1)
    #expect(idx.range(ofLine: 1) == NSRange(location: 2, length: 0))
    #expect(idx.range(ofLine: 0) == NSRange(location: 0, length: 2))
}

@Test func lineIndexCRLF() {
    let idx = LineIndex("a\r\nbb\r\n\r\nc")
    #expect(idx.lineCount == 4)
    #expect(idx.lineStarts == [0, 3, 7, 9])
    #expect(idx.contentRange(ofLine: 0) == NSRange(location: 0, length: 1))
    #expect(idx.range(ofLine: 0) == NSRange(location: 0, length: 3))
    #expect(idx.contentRange(ofLine: 2) == NSRange(location: 7, length: 0))
    // Between \r and \n still belongs to line 0.
    #expect(idx.line(containing: 2) == 0)
    #expect(idx.line(containing: 3) == 1)
}

@Test func lineIndexLoneCR() {
    let idx = LineIndex("a\rb\r\rc")
    #expect(idx.lineStarts == [0, 2, 4, 5])
    #expect(idx.contentRange(ofLine: 1) == NSRange(location: 2, length: 1))
}

@Test func lineIndexMixedTerminators() {
    let idx = LineIndex("a\nb\r\nc\rd")
    #expect(idx.lineCount == 4)
    #expect(idx.lineStarts == [0, 2, 5, 7])
}

@Test func lineIndexUsesUTF16Offsets() {
    // 😀 is two UTF-16 units; "é" written with a combining accent is two units too.
    let text = "😀x\ne\u{301}y\nz"
    let idx = LineIndex(text)
    #expect(idx.length == (text as NSString).length)
    #expect(idx.lineStarts == [0, 4, 8])
    #expect(idx.contentRange(ofLine: 0) == NSRange(location: 0, length: 3))
    #expect(idx.contentRange(ofLine: 1) == NSRange(location: 4, length: 3))
    #expect(idx.line(containing: 5) == 1)
    let pos = idx.position(of: 6)
    #expect(pos.line == 1 && pos.column == 2)
}

@Test func lineIndexRangeOfLines() {
    let idx = LineIndex("a\nb\nc\nd")
    #expect(idx.range(ofLines: 1..<3) == NSRange(location: 2, length: 4))
    #expect(idx.range(ofLines: 0..<4) == NSRange(location: 0, length: 7))
    #expect(idx.range(ofLines: 2..<2).length == 0)
}

@Test func lineIndexClampsOutOfRangeLines() {
    let idx = LineIndex("a\nb")
    #expect(idx.range(ofLine: 99) == idx.range(ofLine: 1))
    #expect(idx.range(ofLine: -3) == idx.range(ofLine: 0))
}

@Test func lineIndexIsLinearOnLargeInput() {
    let text = String(repeating: "lorem ipsum dolor sit amet\n", count: 50_000)
    let idx = LineIndex(text)
    #expect(idx.lineCount == 50_001)
    #expect(idx.line(containing: idx.lineStarts[31_337] + 3) == 31_337)
}
