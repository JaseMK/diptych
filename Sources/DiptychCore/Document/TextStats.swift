import Foundation

/// Word, character and reading-time counts for the status bar.
public struct TextStats: Equatable, Sendable {
    public var words: Int
    public var characters: Int

    public static let zero = TextStats(words: 0, characters: 0)
    /// Average adult silent reading speed used for the estimate.
    public static let wordsPerMinute = 230

    public init(words: Int, characters: Int) {
        self.words = words
        self.characters = characters
    }

    /// Whole minutes, rounded to nearest, at least 1 for any non-empty text; 0 for no words.
    public var readingMinutes: Int {
        words == 0 ? 0 : max(1, Int((Double(words) / Double(Self.wordsPerMinute)).rounded()))
    }

    /// Counts `text`.
    ///
    /// - A *word* is a run of non-whitespace characters that contains a letter or digit; each CJK
    ///   ideograph / kana counts as its own word.
    /// - *Characters* are user-perceived characters (grapheme clusters), spaces included, line breaks excluded.
    public static func compute(_ text: String) -> TextStats {
        var words = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x80 {
                // ASCII fast path.
                let isAlnum = (v >= 0x30 && v <= 0x39) || (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
                if isAlnum {
                    if !inWord { words += 1; inWord = true }
                } else if v == 0x20 || (v >= 0x09 && v <= 0x0D) {
                    inWord = false
                }
                continue
            }
            if isCJK(v) {
                words += 1
                inWord = false
            } else if scalar.properties.isWhitespace {
                inWord = false
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                if !inWord { words += 1; inWord = true }
            }
        }

        var characters = 0
        for ch in text where !ch.isNewline { characters += 1 }
        return TextStats(words: words, characters: characters)
    }

    private static func isCJK(_ v: UInt32) -> Bool {
        switch v {
        case 0x3040...0x30FF,      // Hiragana, Katakana
             0x3400...0x4DBF,      // CJK extension A
             0x4E00...0x9FFF,      // CJK unified ideographs
             0xF900...0xFAFF,      // compatibility ideographs
             0x20000...0x2FA1F:    // extensions B...
            return true
        default:
            return false
        }
    }
}
