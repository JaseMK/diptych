import Foundation

/// Line-ending style of a document as found on disk.
public enum LineEnding: String, Equatable, Sendable {
    case lf, crlf, cr

    public var string: String {
        switch self {
        case .lf: return "\n"
        case .crlf: return "\r\n"
        case .cr: return "\r"
        }
    }
}

/// The text encoding a file was read with.
public enum DetectedEncoding: Equatable, Sendable {
    case utf8
    case utf8WithBOM
    /// Mostly valid UTF-8 with a few invalid bytes, which were replaced with U+FFFD.
    case utf8Lossy
    /// UTF-16 with a byte-order mark.
    case utf16(bigEndian: Bool)
    case windows1252
    /// Bytes Windows-1252 leaves undefined were present; every byte maps 1:1.
    case isoLatin1
}

/// Result of decoding a file's bytes.
public struct DecodedText: Equatable, Sendable {
    /// The text exactly as decoded (line endings untouched, BOM removed).
    public var text: String
    public var encoding: DetectedEncoding
    /// Dominant line-ending style (LF for files with no line breaks).
    public var lineEnding: LineEnding

    public init(text: String, encoding: DetectedEncoding, lineEnding: LineEnding) {
        self.text = text
        self.encoding = encoding
        self.lineEnding = lineEnding
    }
}

public enum TextDecoding {
    /// Decodes `data`, in order: UTF-8 (BOM stripped), UTF-16 (BOM required), mostly-valid UTF-8
    /// (lossy), Windows-1252, ISO Latin-1. Never uses open-ended encoding detection: guessing an
    /// exotic encoding (e.g. Cyrillic for a UTF-8 file with one stray byte) and saving it back would
    /// silently corrupt every non-ASCII character.
    public static func decode(_ data: Data) -> DecodedText {
        if data.isEmpty { return DecodedText(text: "", encoding: .utf8, lineEnding: .lf) }

        func result(_ s: String, _ e: DetectedEncoding) -> DecodedText {
            DecodedText(text: s, encoding: e, lineEnding: detectLineEnding(s))
        }

        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            if let s = String(data: Data(data.dropFirst(3)), encoding: .utf8) { return result(s, .utf8WithBOM) }
        } else if let s = String(data: data, encoding: .utf8) {
            return result(s, .utf8)
        }

        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            let bigEndian = data.first == 0xFE
            if let s = String(data: Data(data.dropFirst(2)), encoding: bigEndian ? .utf16BigEndian : .utf16LittleEndian) {
                return result(s, .utf16(bigEndian: bigEndian))
            }
        }

        if looksMostlyUTF8(data) {
            return result(String(decoding: data, as: UTF8.self), .utf8Lossy)
        }

        if let s = String(data: data, encoding: .windowsCP1252) { return result(s, .windows1252) }
        return result(String(data: data, encoding: .isoLatin1) ?? "", .isoLatin1)
    }

    /// True when the data contains well-formed UTF-8 multi-byte sequences and at least as many of
    /// them as invalid bytes — i.e. a UTF-8 file with a few damaged bytes, not a legacy 8-bit file.
    /// (In real Latin-1/CP1252 text, accented letters almost never form valid UTF-8 sequences.)
    static func looksMostlyUTF8(_ data: Data) -> Bool {
        var valid = 0, invalid = 0
        let bytes = [UInt8](data)
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            let length: Int
            switch b {
            case 0x00...0x7F: i += 1; continue
            case 0xC2...0xDF: length = 2
            case 0xE0...0xEF: length = 3
            case 0xF0...0xF4: length = 4
            default: invalid += 1; i += 1; continue
            }
            var ok = i + length <= bytes.count
            if ok { for k in 1..<length where bytes[i + k] & 0xC0 != 0x80 { ok = false; break } }
            if ok { valid += 1; i += length } else { invalid += 1; i += 1 }
        }
        return valid > 0 && valid >= invalid
    }

    /// Bytes for saving in the file's original encoding when it can represent `text`
    /// (falling back to UTF-8), with the original line-ending style re-applied.
    /// A lossily decoded file is saved as clean UTF-8.
    public static func encode(_ text: String, as encoding: DetectedEncoding, lineEnding: LineEnding) -> Data {
        let out = lineEnding == .lf ? text : normalizeLineEndings(text, to: lineEnding)
        switch encoding {
        case .utf8, .utf8Lossy:
            return Data(out.utf8)
        case .utf8WithBOM:
            return Data([0xEF, 0xBB, 0xBF]) + Data(out.utf8)
        case .utf16(let bigEndian):
            let bom: [UInt8] = bigEndian ? [0xFE, 0xFF] : [0xFF, 0xFE]
            if let d = out.data(using: bigEndian ? .utf16BigEndian : .utf16LittleEndian) { return Data(bom) + d }
        case .windows1252:
            if let d = out.data(using: .windowsCP1252, allowLossyConversion: false) { return d }
        case .isoLatin1:
            if let d = out.data(using: .isoLatin1, allowLossyConversion: false) { return d }
        }
        return Data(out.utf8)
    }

    /// Counts CRLF, lone LF and lone CR and returns the most common style (LF on ties / no breaks).
    public static func detectLineEnding(_ text: String) -> LineEnding {
        var crlf = 0, lf = 0, cr = 0
        var previousWasCR = false
        for b in text.utf8 {
            if b == 0x0A {
                if previousWasCR { crlf += 1; cr -= 1 } else { lf += 1 }
                previousWasCR = false
            } else if b == 0x0D {
                cr += 1
                previousWasCR = true
            } else {
                previousWasCR = false
            }
        }
        if crlf > lf && crlf >= cr { return .crlf }
        if cr > lf && cr > crlf { return .cr }
        return .lf
    }

    /// UTF-8 bytes for saving. For CRLF / CR files every line break is normalised to the original
    /// style (so lines typed as bare "\n" in the editor don't create a mixed file). LF files are
    /// written untouched. A UTF-8 BOM is kept if the file had one.
    public static func encode(_ text: String, lineEnding: LineEnding = .lf, writeBOM: Bool = false) -> Data {
        let out = lineEnding == .lf ? text : normalizeLineEndings(text, to: lineEnding)
        var data = Data()
        if writeBOM { data.append(contentsOf: [0xEF, 0xBB, 0xBF]) }
        data.append(contentsOf: out.utf8)
        return data
    }

    /// Rewrites every CRLF / lone CR / lone LF as `style`.
    public static func normalizeLineEndings(_ text: String, to style: LineEnding) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count + text.utf8.count / 16)
        let eol = Array(style.string.utf8)
        var previousWasCR = false
        for b in text.utf8 {
            if b == 0x0D {
                bytes.append(contentsOf: eol)
                previousWasCR = true
            } else if b == 0x0A {
                if !previousWasCR { bytes.append(contentsOf: eol) }
                previousWasCR = false
            } else {
                bytes.append(b)
                previousWasCR = false
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
