import Foundation

/// Encodes Swift values as JavaScript literals for `evaluateJavaScript`.
///
/// Markdown must only ever reach JavaScript through these helpers, never through string interpolation
/// of raw text.
public enum JSLiteral {
    /// A double-quoted JavaScript string literal for `text`. Always valid JS, whatever the content:
    /// quotes, backslashes, newlines, `</script>`, U+2028/2029 and emoji are all safely escaped.
    public static func string(_ text: String) -> String {
        var out = "\""
        out.reserveCapacity(text.utf8.count + 2)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "<": out += "\\u003C"            // so "</script>" and "<!--" can never appear
            case "\u{2028}", "\u{2029}":
                out += String(format: "\\u%04X", scalar.value)
            case let s where s.value < 0x20 || s.value == 0x7F:
                out += String(format: "\\u%04X", s.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    /// A JavaScript number literal for `value`; non-finite values become `0`.
    public static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return String(value)
    }
}
