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
    /// Anything the system detector recognised (UTF-16 with BOM, etc.), by raw NSStringEncoding value.
    case detected(UInt)
    case windows1252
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
    /// Decodes `data` as UTF-8 (stripping a BOM), then via system encoding detection, then Windows-1252.
    public static func decode(_ data: Data) -> DecodedText {
        if data.isEmpty { return DecodedText(text: "", encoding: .utf8, lineEnding: .lf) }

        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        if data.starts(with: bom) {
            if let s = String(data: Data(data.dropFirst(3)), encoding: .utf8) {
                return DecodedText(text: s, encoding: .utf8WithBOM, lineEnding: detectLineEnding(s))
            }
        } else if let s = String(data: data, encoding: .utf8) {
            return DecodedText(text: s, encoding: .utf8, lineEnding: detectLineEnding(s))
        }

        // Not valid UTF-8: ask the system, preferring Western encodings for ambiguous 8-bit data.
        var converted: NSString?
        var lossy = ObjCBool(false)
        let raw = NSString.stringEncoding(
            for: data,
            encodingOptions: [
                .suggestedEncodingsKey: [String.Encoding.windowsCP1252.rawValue, String.Encoding.isoLatin1.rawValue],
                .useOnlySuggestedEncodingsKey: false,
                .allowLossyKey: false,
            ],
            convertedString: &converted,
            usedLossyConversion: &lossy
        )
        if raw != 0, !lossy.boolValue, let s = converted as String? {
            let enc = String.Encoding(rawValue: raw)
            if enc == .windowsCP1252 || enc == .isoLatin1 || enc == .macOSRoman {
                // Western single-byte guesses are all read as Windows-1252, which matches Latin-1 for
                // printable characters and is what most editors that write these files intend.
                if let w = String(data: data, encoding: .windowsCP1252) {
                    return DecodedText(text: w, encoding: .windows1252, lineEnding: detectLineEnding(w))
                }
            }
            return DecodedText(text: s, encoding: .detected(raw), lineEnding: detectLineEnding(s))
        }

        // Windows-1252 leaves a few bytes undefined; Latin-1 maps every byte.
        let s = String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? ""
        return DecodedText(text: s, encoding: .windows1252, lineEnding: detectLineEnding(s))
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
