import Foundation

/// Pure logic for auto-pairing brackets and wrapping the selection while typing. Works on one line at a
/// time (the caller passes the line without its terminator), so a keystroke never needs the whole text.
///
/// - **Pairing** (no selection): typing `(`, `[` or `` ` `` inserts the closer after the cursor, but only when
///   the next character is whitespace, the end of the line or closing punctuation (never inside a word),
///   the previous character is not a backslash, and the line is not inside a fence or front matter or an
///   inline code span. A backtick is not paired right after another backtick, so typing ``` ``` ``` for a
///   code fence ends with exactly three backticks. `"` and `'` are never paired (prose uses them as
///   apostrophes and quotes), and neither are `*` and `_` (list markers; emphasis is ambiguous).
/// - **Typing over a closer:** typing `)` or `]` when the next character is that closer and the line has an
///   unmatched opener before the cursor just moves over it; the same for a backtick inside an inline code span.
/// - **Backspace** between an empty pair (`(‸)`, `[‸]`, `` `‸` ``) deletes both characters.
/// - **Wrapping** (non-empty selection inside one line): typing `*`, `_`, `` ` ``, `~`, `=`, `(` or `[` wraps
///   the selection, with `(`/`[` adding their closers, and keeps the inner text selected so typing `*`
///   twice makes bold. A selection that spans lines is never wrapped (the typed character replaces it as
///   usual), and nothing happens inside a fence or front matter.
///
/// Limitation: whether a backtick is inside an inline code span is judged from the line alone (counting
/// backtick runs before the cursor), so a span that continues from the previous line is not recognised.
public enum AutoPair {
    public enum Action: Sendable, Equatable {
        /// Only move the cursor to this column in the line (typing over a closer).
        case moveCursor(to: Int)
        /// Replace text and set the selection, both in columns of the line.
        case edit(TextEdit)

        /// The same action with columns shifted by `offset`, e.g. the line's start in the document.
        public func shifted(by offset: Int) -> Action {
            switch self {
            case .moveCursor(let c): return .moveCursor(to: c + offset)
            case .edit(let e):
                return .edit(TextEdit(range: NSRange(location: e.range.location + offset, length: e.range.length),
                                      replacement: e.replacement,
                                      selection: NSRange(location: e.selection.location + offset, length: e.selection.length)))
            }
        }
    }

    static let openers: [Character: Character] = ["(": ")", "[": "]", "`": "`"]
    static let wrappers: [Character: Character] = ["(": ")", "[": "]", "`": "`", "*": "*", "_": "_", "~": "~", "=": "="]
    static let closingPunctuation: Set<Character> = [")", "]", "}", ">", ".", ",", ";", ":", "!", "?", "\"", "'", "\u{201D}", "\u{2019}", "\u{00BB}"]

    /// The reaction to typing `typed` with `selection` (UTF-16 columns in `line`; it must lie inside the
    /// line). Nil means "insert the character as usual".
    public static func action(typing typed: String, line: String, selection: NSRange, lineState: MarkdownLineState) -> Action? {
        guard lineState == .normal, typed.count == 1, let ch = typed.first else { return nil }
        let u = Array(line.utf16)
        let loc = selection.location, end = NSMaxRange(selection)
        guard loc >= 0, end <= u.count, selection.length >= 0 else { return nil }

        if selection.length > 0 {
            guard let closer = wrappers[ch] else { return nil }
            let inner = String(decoding: u[loc..<end], as: UTF16.self)
            let replacement = typed + inner + String(closer)
            return .edit(TextEdit(range: selection, replacement: replacement,
                                  selection: NSRange(location: loc + typed.utf16.count, length: selection.length)))
        }

        let before = u[..<loc]
        let insideCode = isInsideCode(before)
        let next: Character? = loc < u.count ? (UnicodeScalar(u[loc]).map(Character.init) ?? "\u{FFFD}") : nil

        // Typing over a closer.
        if let next, next == ch {
            if ch == ")" || ch == "]", hasUnmatchedOpener(before, opener: ch == ")" ? 0x28 : 0x5B, closer: ch == ")" ? 0x29 : 0x5D) {
                return .moveCursor(to: loc + 1)
            }
            if ch == "`", insideCode { return .moveCursor(to: loc + 1) }
        }

        // Pairing.
        guard let closer = openers[ch], !insideCode else { return nil }
        if let p = before.last, p == 0x5C { return nil }
        if ch == "`", before.last == 0x60 { return nil }
        if let next, !next.isWhitespace, !closingPunctuation.contains(next) { return nil }
        return .edit(TextEdit(range: selection, replacement: typed + String(closer),
                              selection: NSRange(location: loc + 1, length: 0)))
    }

    /// Backspace with the cursor at column `cursor`: deletes an empty auto-pair. Nil means "delete one
    /// character as usual".
    public static func backspace(line: String, cursor: Int, lineState: MarkdownLineState) -> TextEdit? {
        guard lineState == .normal else { return nil }
        let u = Array(line.utf16)
        guard cursor >= 1, cursor < u.count,
              let open = UnicodeScalar(u[cursor - 1]).map(Character.init), let close = UnicodeScalar(u[cursor]).map(Character.init),
              openers[open] == close else { return nil }
        if open == "`" {
            // Leave runs of backticks (fences, double-backtick spans) alone.
            if cursor >= 2, u[cursor - 2] == 0x60 { return nil }
            if cursor + 1 < u.count, u[cursor + 1] == 0x60 { return nil }
        }
        return TextEdit(range: NSRange(location: cursor - 1, length: 2), replacement: "",
                        selection: NSRange(location: cursor - 1, length: 0))
    }

    // MARK: - Helpers

    /// An odd number of backtick runs (a run of any length, not escaped) comes before the cursor.
    static func isInsideCode(_ before: ArraySlice<UInt16>) -> Bool {
        var runs = 0
        var i = before.startIndex
        while i < before.endIndex {
            if before[i] == 0x5C { i += 2; continue }
            if before[i] == 0x60 {
                runs += 1
                while i < before.endIndex, before[i] == 0x60 { i += 1 }
                continue
            }
            i += 1
        }
        return runs % 2 == 1
    }

    /// More `opener`s than `closer`s before the cursor.
    static func hasUnmatchedOpener(_ before: ArraySlice<UInt16>, opener: UInt16, closer: UInt16) -> Bool {
        var depth = 0
        for c in before {
            if c == opener { depth += 1 } else if c == closer { depth -= 1 }
        }
        return depth > 0
    }
}
