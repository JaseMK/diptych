import Foundation

/// A replacement of `range` in the original text by `replacement`, plus where the selection goes
/// afterwards (in the coordinates of the edited text).
public struct TextEdit: Sendable, Equatable {
    public var range: NSRange
    public var replacement: String
    public var selection: NSRange
    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }
}

/// Pure logic for the Return key in lists and block quotes.
public enum ListContinuation {
    public enum Action: Sendable, Equatable {
        /// Let the text view insert a plain newline.
        case none
        /// Insert this whole string (a newline plus the continued prefix) at the cursor.
        case insert(String)
        /// The item is empty: replace the first `length` UTF-16 units of the line (from its start)
        /// with `replacement`, ending the list or quote.
        case endList(length: Int, replacement: String)
    }

    /// - Parameters:
    ///   - line: the current line's content, without its terminator.
    ///   - cursor: UTF-16 offset of the insertion point within `line`.
    public static func action(forLine line: String, cursor: Int) -> Action {
        let u = Array(line.utf16)
        let n = u.count
        func isWS(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 }

        var p = 0
        while p < n, isWS(u[p]) { p += 1 }
        let indentEnd = p

        // Block quote markers: `>` optionally followed by one space, possibly nested.
        var quoteEnd = p
        while quoteEnd < n, u[quoteEnd] == 0x3E {
            quoteEnd += 1
            if quoteEnd < n, u[quoteEnd] == 0x20 { quoteEnd += 1 }
            var q = quoteEnd
            while q < n, isWS(u[q]) { q += 1 }
            if q < n, u[q] == 0x3E { quoteEnd = q }
        }
        let quoteText = String(decoding: u[0..<quoteEnd], as: UTF16.self)
        p = quoteEnd
        while p < n, isWS(u[p]) { p += 1 }
        let afterQuoteWS = p

        // List marker.
        var marker: String? = nil
        var markerEnd = p
        var next = ""
        if p < n {
            let c = u[p]
            if c == 0x2D || c == 0x2B || c == 0x2A {
                if p + 1 == n || isWS(u[p + 1]) {
                    marker = String(decoding: [c], as: UTF16.self)
                    markerEnd = p + 1
                    next = String(decoding: [c], as: UTF16.self)
                }
            } else if c >= 0x30 && c <= 0x39 {
                var q = p
                while q < n, u[q] >= 0x30, u[q] <= 0x39 { q += 1 }
                if q - p <= 9, q < n, u[q] == 0x2E || u[q] == 0x29, q + 1 == n || isWS(u[q + 1]) {
                    let number = Int(String(decoding: u[p..<q], as: UTF16.self)) ?? 0
                    let delim = String(decoding: [u[q]], as: UTF16.self)
                    marker = String(decoding: u[p...q], as: UTF16.self)
                    markerEnd = q + 1
                    next = "\(number + 1)\(delim)"
                }
            }
        }

        if marker != nil {
            var q = markerEnd
            while q < n, isWS(u[q]) { q += 1 }
            let gap = String(decoding: u[markerEnd..<q], as: UTF16.self)
            var contentStart = q
            var task = false
            if q + 2 < n, u[q] == 0x5B, u[q + 1] == 0x20 || u[q + 1] == 0x78 || u[q + 1] == 0x58, u[q + 2] == 0x5D,
               q + 3 == n || isWS(u[q + 3]) {
                task = true
                var r = q + 3
                while r < n, isWS(u[r]) { r += 1 }
                contentStart = r
            }
            let rest = u[contentStart..<n]
            if rest.allSatisfy(isWS) {
                // Empty item inside a block quote: end the list, keeping the quote prefix.
                if quoteEnd > indentEnd { return .endList(length: n, replacement: quoteText) }
                // Empty nested item: move it out one level instead of ending the whole list.
                if indentEnd > 0 {
                    var remove = 0
                    if u[0] == 0x09 { remove = 1 } else {
                        while remove < 4, remove < indentEnd, u[remove] == 0x20 { remove += 1 }
                    }
                    return .endList(length: n, replacement: String(decoding: u[remove..<n], as: UTF16.self))
                }
                // Empty top-level item: end the list and leave a blank line, so the next paragraph is not
                // swallowed into the last item (a following line would otherwise be a lazy continuation).
                return .endList(length: n, replacement: "\n")
            }
            guard cursor >= q else { return .none }
            var prefix = String(decoding: u[0..<afterQuoteWS], as: UTF16.self)
            prefix += next + (gap.isEmpty ? " " : gap)
            if task { prefix += "[ ] " }
            return .insert("\n" + prefix)
        }

        if quoteEnd > indentEnd {
            let rest = u[afterQuoteWS..<n]
            if rest.isEmpty { return .endList(length: n, replacement: "") }
            guard cursor >= quoteEnd else { return .none }
            return .insert("\n" + String(decoding: u[0..<afterQuoteWS], as: UTF16.self))
        }

        // Plain line: keep its indentation.
        if indentEnd > 0, cursor >= indentEnd, indentEnd < n {
            return .insert("\n" + String(decoding: u[0..<indentEnd], as: UTF16.self))
        }
        return .none
    }
}

/// Pure logic for Shift-Return: a new line *inside* the current list item or quote, with no new marker.
public enum SoftBreak {
    /// The text to insert (a newline plus the continuation indent) for a line break at the end of
    /// `line`'s prefix. In a list item the new line is indented to the item's text, so it stays part
    /// of the item; in a block quote the quote markers are repeated; elsewhere the indentation is kept.
    /// The full Shift-Return insertion: a hard line break (`\\` at the end of the line, so the preview
    /// shows a new line rather than a space) plus the continuation indent. No `\\` is added when the
    /// text before the cursor is empty or already ends in a hard break.
    public static func hardBreak(forLineBeforeCursor line: String) -> String {
        let column = insertion(forLine: line).utf16.count - 1   // where the line's text starts
        let units = Array(line.utf16)
        let text = column < units.count ? String(decoding: units[column...], as: UTF16.self) : ""
        let hasContent = !text.trimmingCharacters(in: .whitespaces).isEmpty
        let alreadyBroken = line.hasSuffix("\\") || line.hasSuffix("  ")
        return (hasContent && !alreadyBroken ? "\\" : "") + insertion(forLine: line)
    }

    /// For a continuation line inside a list item (indented to the item's text, with no marker of its
    /// own), the item line it belongs to. `previousLines` are the lines above, nearest first; the
    /// search stops at a blank line. nil when the line is not such a continuation.
    public static func owningItem(ofContinuation line: String, previousLines: [String]) -> String? {
        let indent = line.prefix { $0 == " " }.count
        guard indent > 0, !line.trimmingCharacters(in: .whitespaces).isEmpty,
              insertion(forLine: line) == "\n" + String(repeating: " ", count: indent) else { return nil }
        for previous in previousLines {
            if previous.trimmingCharacters(in: .whitespaces).isEmpty { return nil }
            let column = insertion(forLine: previous).utf16.count - 1
            let ownIndent = previous.prefix { $0 == " " }.count
            if column == indent && ownIndent < indent { return previous }   // the item (it has a marker)
            if ownIndent != indent { return nil }                           // something else: give up
        }
        return nil
    }

    public static func insertion(forLine line: String) -> String {
        let u = Array(line.utf16)
        let n = u.count
        func isWS(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 }
        var p = 0
        while p < n, isWS(u[p]) { p += 1 }
        // Quote markers.
        var quoteEnd = p
        while quoteEnd < n, u[quoteEnd] == 0x3E {
            quoteEnd += 1
            if quoteEnd < n, u[quoteEnd] == 0x20 { quoteEnd += 1 }
            var q = quoteEnd
            while q < n, isWS(u[q]) { q += 1 }
            if q < n, u[q] == 0x3E { quoteEnd = q }
        }
        p = quoteEnd
        while p < n, isWS(u[p]) { p += 1 }
        let afterQuoteWS = p
        // List marker.
        var markerEnd: Int?
        if p < n {
            let c = u[p]
            if (c == 0x2D || c == 0x2B || c == 0x2A), p + 1 == n || isWS(u[p + 1]) {
                markerEnd = p + 1
            } else if c >= 0x30 && c <= 0x39 {
                var q = p
                while q < n, u[q] >= 0x30, u[q] <= 0x39 { q += 1 }
                if q - p <= 9, q < n, u[q] == 0x2E || u[q] == 0x29, q + 1 == n || isWS(u[q + 1]) { markerEnd = q + 1 }
            }
        }
        let prefix = String(decoding: u[0..<afterQuoteWS], as: UTF16.self)
        guard let markerEnd else { return "\n" + prefix }
        var contentStart = markerEnd
        while contentStart < n, isWS(u[contentStart]) { contentStart += 1 }
        if contentStart == markerEnd { contentStart += 1 }   // "-" alone: content would start after one space
        return "\n" + prefix + String(repeating: " ", count: contentStart - afterQuoteWS)
    }
}

/// Pure logic for wrapping the selection in `*` / `**` and unwrapping it again.
public enum EmphasisToggle {
    /// - Parameters:
    ///   - marker: `"*"` (italic) or `"**"` (bold).
    ///   - text: the whole document.
    ///   - selection: the current selection (UTF-16), possibly empty.
    public static func edit(marker: String, in text: String, selection: NSRange) -> TextEdit {
        let ns = text as NSString
        let m = marker.utf16.count
        let sel = NSRange(location: min(selection.location, ns.length),
                          length: min(selection.length, max(0, ns.length - min(selection.location, ns.length))))
        let star: unichar = 0x2A

        // Asterisks immediately around the selection.
        var before = 0
        while sel.location - before > 0, ns.character(at: sel.location - before - 1) == star { before += 1 }
        var after = 0
        while sel.location + sel.length + after < ns.length, ns.character(at: sel.location + sel.length + after) == star { after += 1 }
        let around = min(before, after)
        if present(m, around) {
            let whole = NSRange(location: sel.location - m, length: sel.length + 2 * m)
            let inner = ns.substring(with: sel)
            return TextEdit(range: whole, replacement: inner, selection: NSRange(location: sel.location - m, length: sel.length))
        }

        // Asterisks inside the selection's ends.
        if sel.length > 0 {
            var lead = 0
            while lead < sel.length, ns.character(at: sel.location + lead) == star { lead += 1 }
            var trail = 0
            while trail < sel.length - lead, ns.character(at: sel.location + sel.length - trail - 1) == star { trail += 1 }
            if present(m, min(lead, trail)) {
                let inner = NSRange(location: sel.location + m, length: sel.length - 2 * m)
                return TextEdit(range: sel, replacement: ns.substring(with: inner),
                                selection: NSRange(location: sel.location, length: inner.length))
            }
        }

        let selected = ns.substring(with: sel)
        return TextEdit(range: sel, replacement: marker + selected + marker,
                        selection: NSRange(location: sel.location + m, length: sel.length))
    }

    /// Whether `count` asterisks on each side already include the `m`-asterisk style.
    private static func present(_ m: Int, _ count: Int) -> Bool {
        m >= 2 ? count >= 2 : count % 2 == 1
    }
}
