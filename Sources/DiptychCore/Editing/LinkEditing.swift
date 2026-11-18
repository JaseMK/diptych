import Foundation

/// Pure logic for ⌘K and for pasting a URL over a selection.
public enum LinkEditing {
    /// The URL in `string` if, once trimmed, it is a single http(s) or mailto URL; otherwise nil.
    public static func url(from string: String?) -> String? {
        guard let string else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for scalar in trimmed.unicodeScalars {
            if scalar.properties.isWhitespace || scalar.properties.generalCategory == .control { return nil }
        }
        let lower = trimmed.lowercased()
        for prefix in ["http://", "https://"] where lower.hasPrefix(prefix) {
            let rest = trimmed.dropFirst(prefix.count)
            guard let first = rest.first, !"/?#".contains(first) else { return nil }
            return trimmed
        }
        if lower.hasPrefix("mailto:") {
            return trimmed.count > "mailto:".count ? trimmed : nil
        }
        return nil
    }

    /// The text of a link destination: the URL itself, or `<url>` when it has unbalanced parentheses.
    public static func destination(for url: String) -> String {
        var depth = 0
        var balanced = true
        for c in url.utf16 {
            if c == 0x28 { depth += 1 }
            if c == 0x29 {
                depth -= 1
                if depth < 0 { balanced = false }
            }
        }
        if depth != 0 { balanced = false }
        return balanced ? url : "<" + url + ">"
    }

    /// ⌘K. A selected URL becomes `[](url)` with the cursor in the brackets; any other selection becomes
    /// `[sel](url)` when `pasteboard` holds a URL (cursor after the link), else `[sel]()` with the cursor
    /// in the parentheses. With no selection the cursor lands in the brackets.
    public static func insertLink(in text: String, selection: NSRange, pasteboard: String?) -> TextEdit {
        let ns = text as NSString
        let sel = clamp(selection, length: ns.length)
        let selected = ns.substring(with: sel)

        if sel.length > 0, let url = url(from: selected) {
            return TextEdit(range: sel, replacement: "[](" + destination(for: url) + ")",
                            selection: NSRange(location: sel.location + 1, length: 0))
        }
        if let url = url(from: pasteboard) {
            let replacement = "[" + selected + "](" + destination(for: url) + ")"
            let caret = selected.isEmpty ? sel.location + 1 : sel.location + replacement.utf16.count
            return TextEdit(range: sel, replacement: replacement, selection: NSRange(location: caret, length: 0))
        }
        let caret = selected.isEmpty ? sel.location + 1 : sel.location + 1 + sel.length + 2
        return TextEdit(range: sel, replacement: "[" + selected + "]()", selection: NSRange(location: caret, length: 0))
    }

    /// Pasting `pasted` over `selection`: `[sel](url)` when the pasted text is a single URL, the selection
    /// is non-empty, on one line, not itself a URL, and neither end lies inside an inline code span.
    /// Returns nil when the paste should be a plain replacement. The caller must also check that the
    /// selection is outside a fenced code block.
    public static func linkOverSelection(in text: String, selection: NSRange, pasted: String) -> TextEdit? {
        let ns = text as NSString
        guard selection.length > 0, selection.location >= 0, NSMaxRange(selection) <= ns.length,
              let url = url(from: pasted) else { return nil }
        let selected = ns.substring(with: selection)
        guard !selected.contains(where: \.isNewline), self.url(from: selected) == nil,
              !isInsideInlineCode(in: text, selection: selection) else { return nil }
        let replacement = "[" + selected + "](" + destination(for: url) + ")"
        return TextEdit(range: selection, replacement: replacement,
                        selection: NSRange(location: selection.location + replacement.utf16.count, length: 0))
    }

    /// Whether the start or end of `selection` falls strictly inside a code span of its line. A selection
    /// that covers a whole span (backticks included) is not inside it.
    public static func isInsideInlineCode(in text: String, selection: NSRange) -> Bool {
        let ns = text as NSString
        let sel = clamp(selection, length: ns.length)
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: sel.location, length: 0))
        var units = [UInt16](repeating: 0, count: contentsEnd - start)
        if !units.isEmpty { ns.getCharacters(&units, range: NSRange(location: start, length: contentsEnd - start)) }
        let a = sel.location - start
        let b = NSMaxRange(sel) - start
        for span in codeSpans(in: units) {
            if a > span.lowerBound && a < span.upperBound { return true }
            if b > span.lowerBound && b < span.upperBound { return true }
        }
        return false
    }

    /// Ranges (UTF-16 offsets in `units`, delimiters included) of the inline code spans of one line.
    static func codeSpans(in units: [UInt16]) -> [Range<Int>] {
        let n = units.count
        var spans: [Range<Int>] = []
        var i = 0
        while i < n {
            let c = units[i]
            if c == 0x5C { i += 2; continue }
            guard c == 0x60 else { i += 1; continue }
            var k = 0
            while i + k < n, units[i + k] == 0x60 { k += 1 }
            var j = i + k
            var closeEnd: Int? = nil
            while j < n {
                if units[j] == 0x60 {
                    var m = 0
                    while j + m < n, units[j + m] == 0x60 { m += 1 }
                    if m == k { closeEnd = j + m; break }
                    j += m
                } else {
                    j += 1
                }
            }
            if let closeEnd {
                spans.append(i..<closeEnd)
                i = closeEnd
            } else {
                i += k
            }
        }
        return spans
    }

    private static func clamp(_ r: NSRange, length: Int) -> NSRange {
        let loc = min(max(r.location, 0), length)
        return NSRange(location: loc, length: min(max(r.length, 0), length - loc))
    }
}
