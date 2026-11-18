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

@Test func utf8WithOneStrayByteStaysUTF8() {
    // Review finding: this used to be "detected" as Windows-1251 and saved back as mojibake.
    var data = Data("Café — naïve résumé\n".utf8)
    data.append(0xFF)
    data.append(contentsOf: Array(" end\n".utf8))
    let d = TextDecoding.decode(data)
    #expect(d.encoding == .utf8Lossy)
    #expect(d.text == "Café — naïve résumé\n\u{FFFD} end\n")
    #expect(TextDecoding.encode(d.text, as: d.encoding, lineEnding: d.lineEnding) == Data(d.text.utf8))
}

@Test func latin1RoundTripsInOriginalEncoding() {
    let original = "Grüße, déjà vu, £5\r\n".data(using: .windowsCP1252)!
    let d = TextDecoding.decode(original)
    #expect(d.encoding == .windows1252)
    #expect(TextDecoding.encode(d.text, as: d.encoding, lineEnding: d.lineEnding) == original)
}

@Test func windows1252FallsBackToUTF8WhenTextNotRepresentable() {
    let d = TextDecoding.decode("Café\n".data(using: .windowsCP1252)!)
    let edited = d.text + "日本\n"
    #expect(TextDecoding.encode(edited, as: d.encoding, lineEnding: d.lineEnding) == Data(edited.utf8))
}

@Test func utf16RoundTripsWithBOM() {
    var original = Data([0xFF, 0xFE])
    original.append("# Hi\n".data(using: .utf16LittleEndian)!)
    let d = TextDecoding.decode(original)
    #expect(d.encoding == .utf16(bigEndian: false))
    #expect(TextDecoding.encode(d.text, as: d.encoding, lineEnding: d.lineEnding) == original)
}

@Test func undefinedCP1252BytesFallBackToLatin1() {
    let d = TextDecoding.decode(Data([0x41, 0x81, 0x42]))
    #expect(d.encoding == .isoLatin1)
    #expect(d.text.unicodeScalars.map(\.value) == [0x41, 0x81, 0x42])
}
