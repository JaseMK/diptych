import Foundation
import Testing
@testable import DiptychCore

@Test func decodesPlainUTF8() {
    let d = TextDecoding.decode(Data("héllo\nworld\n".utf8))
    #expect(d.text == "héllo\nworld\n")
    #expect(d.encoding == .utf8)
    #expect(d.lineEnding == .lf)
}

@Test func stripsUTF8BOMAndRewritesIt() {
    var bytes: [UInt8] = [0xEF, 0xBB, 0xBF]
    bytes += Array("# Title\n".utf8)
    let d = TextDecoding.decode(Data(bytes))
    #expect(d.text == "# Title\n")
    #expect(d.encoding == .utf8WithBOM)
    #expect(TextDecoding.encode(d.text, lineEnding: d.lineEnding, writeBOM: true) == Data(bytes))
}

@Test func decodesLatin1AsWindows1252() {
    var bytes: [UInt8] = Array("# Caf".utf8) + [0xE9] + Array(" r".utf8) + [0xE9] + Array("sum".utf8) + [0xE9, 0x0A]
    bytes += Array("na".utf8) + [0xEF] + Array("ve fa".utf8) + [0xE7] + Array("ade, d".utf8) + [0xE9, 0x6A, 0xE0]
    bytes += Array(" vu, ".utf8) + [0xA3] + Array("5.\n".utf8)
    let d = TextDecoding.decode(Data(bytes))
    #expect(d.text.contains("Café résumé"))
    #expect(d.text.contains("naïve façade, déjà vu, £5."))
    #expect(d.encoding == .windows1252)
}

@Test func windows1252SmartQuotes() {
    // 0x93 / 0x94 are curly quotes in Windows-1252 and control characters in Latin-1.
    let d = TextDecoding.decode(Data([0x93, 0x68, 0x69, 0x94]))
    #expect(d.text == "\u{201C}hi\u{201D}")
}

@Test func crlfRoundTrip() {
    let original = Data("one\r\ntwo\r\nthree\r\n".utf8)
    let d = TextDecoding.decode(original)
    #expect(d.lineEnding == .crlf)
    #expect(d.text == "one\r\ntwo\r\nthree\r\n")
    #expect(TextDecoding.encode(d.text, lineEnding: d.lineEnding) == original)
}

@Test func crlfFileNormalisesBareNewlinesTypedInEditor() {
    let saved = TextDecoding.encode("one\r\ntwo\nthree\r\n", lineEnding: .crlf)
    #expect(saved == Data("one\r\ntwo\r\nthree\r\n".utf8))
}

@Test func lfFilesAreWrittenUntouched() {
    let text = "a\nb\r\nc\n"
    #expect(TextDecoding.encode(text, lineEnding: .lf) == Data(text.utf8))
}

@Test func detectsLineEndings() {
    #expect(TextDecoding.detectLineEnding("a\nb\n") == .lf)
    #expect(TextDecoding.detectLineEnding("a\r\nb\r\n") == .crlf)
    #expect(TextDecoding.detectLineEnding("a\rb\rc") == .cr)
    #expect(TextDecoding.detectLineEnding("no breaks") == .lf)
    #expect(TextDecoding.detectLineEnding("a\r\nb\r\nc\n") == .crlf)
}

@Test func emptyFile() {
    let d = TextDecoding.decode(Data())
    #expect(d.text.isEmpty)
    #expect(d.encoding == .utf8)
    #expect(d.lineEnding == .lf)
    #expect(TextDecoding.encode("").isEmpty)
}

@Test func decodesUTF16WithBOM() {
    let d = TextDecoding.decode("# Hi\n".data(using: .utf16)!)
    #expect(d.text == "# Hi\n")
}
