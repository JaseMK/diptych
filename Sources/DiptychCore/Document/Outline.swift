import Foundation

/// One heading in the document outline.
public struct OutlineEntry: Equatable, Sendable, Identifiable {
    /// 1...6
    public var level: Int
    /// Heading text with trailing `#`s and light inline markup removed.
    public var title: String
    /// 0-based source line of the heading (for setext headings, the first line of the text).
    public var line: Int
    public var id: Int { line }

    public init(level: Int, title: String, line: Int) {
        self.level = level
        self.title = title
        self.line = line
    }
}

/// Extracts the heading outline from Markdown source. Pure and fast (single pass).
///
/// Recognises ATX (`# Title`) and setext (`Title` over `===` / `---`) headings. Skips YAML front matter,
/// fenced code blocks, indented code, HTML comments and HTML blocks, and block quotes / list items
/// (headings inside containers are not listed).
public enum Outline {
    public static func entries(in text: String) -> [OutlineEntry] {
        var result: [OutlineEntry] = []
        var lineNumber = -1

        // Front matter: only at the very start of the file, and only when it is closed.
        var fenceChar: UInt8 = 0
        var fenceLength = 0
        var inHTMLComment = false
        var inHTMLBlock = false       // ends at a blank line
        // A paragraph being accumulated (for setext headings).
        var paragraphStart: Int?
        var paragraphText = ""

        let frontMatterEnd = frontMatterClosingLine(in: text)

        forEachLine(in: text) { line in
            lineNumber += 1
            let bytes = Array(line.utf8)

            if let end = frontMatterEnd, lineNumber <= end { return }

            // Fenced code.
            if fenceChar != 0 {
                if let (c, n, rest) = fenceOpening(bytes), c == fenceChar, n >= fenceLength, rest.allSatisfy(isSpace) {
                    fenceChar = 0
                }
                return
            }
            if inHTMLComment {
                if line.contains("-->") { inHTMLComment = false }
                return
            }

            let blank = bytes.allSatisfy(isSpace)
            if blank {
                inHTMLBlock = false
                paragraphStart = nil
                return
            }
            if inHTMLBlock { return }

            let indent = leadingSpaces(bytes)

            // Opening fence (can interrupt a paragraph).
            if indent < 4, let (c, n, rest) = fenceOpening(bytes) {
                // A backtick fence's info string may not contain backticks.
                if !(c == UInt8(ascii: "`") && rest.contains(UInt8(ascii: "`"))) {
                    fenceChar = c
                    fenceLength = n
                    paragraphStart = nil
                    return
                }
            }

            // Indented code (cannot interrupt a paragraph).
            if indent >= 4 {
                if paragraphStart == nil { return }
                paragraphText += " " + line.trimmingCharacters(in: .whitespaces)
                return
            }

            let body = Array(bytes[indent...])

            // ATX heading.
            if body.first == UInt8(ascii: "#"), let (level, title) = parseATX(body) {
                if !title.isEmpty { result.append(OutlineEntry(level: level, title: title, line: lineNumber)) }
                paragraphStart = nil
                return
            }

            // Setext underline.
            if let paragraphStartLine = paragraphStart, let level = setextLevel(body) {
                let title = cleanTitle(paragraphText)
                if !title.isEmpty { result.append(OutlineEntry(level: level, title: title, line: paragraphStartLine)) }
                paragraphStart = nil
                return
            }

            // HTML comment / block starts (only when not continuing a paragraph, except comments).
            if body.first == UInt8(ascii: "<") {
                if line.contains("<!--") {
                    if !line.contains("-->") { inHTMLComment = true }
                    paragraphStart = nil
                    return
                }
                if paragraphStart == nil, looksLikeHTMLBlock(body) {
                    inHTMLBlock = true
                    return
                }
            }

            // Containers: not part of the outline and cannot start a setext paragraph.
            if isContainerStart(body) {
                paragraphStart = nil
                return
            }

            // Thematic break (`---`, `***`, `___`) — never a heading when there is no paragraph above.
            if isThematicBreak(body) {
                paragraphStart = nil
                return
            }

            // Plain paragraph text.
            if paragraphStart == nil {
                paragraphStart = lineNumber
                paragraphText = line.trimmingCharacters(in: .whitespaces)
            } else {
                paragraphText += " " + line.trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }

    /// Index of the entry for the section containing the 0-based fractional `line`: the last entry whose
    /// line is at or above the top of the view. `nil` before the first heading.
    public static func currentIndex(in entries: [OutlineEntry], atLine line: Double) -> Int? {
        guard !entries.isEmpty else { return nil }
        let target = Int(max(0, line).rounded(.down))
        var lo = 0
        var hi = entries.count - 1
        var found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if entries[mid].line <= target { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return found
    }

    // MARK: - Helpers

    /// Calls `body` for each line of `text`, splitting on `\n`, `\r\n` and `\r` (as `LineIndex` does).
    private static func forEachLine(in text: String, _ body: (Substring) -> Void) {
        var start = text.utf8.startIndex
        var i = start
        let end = text.utf8.endIndex
        while i < end {
            let c = text.utf8[i]
            if c == 0x0A || c == 0x0D {
                body(text[start..<i])
                var next = text.utf8.index(after: i)
                if c == 0x0D, next < end, text.utf8[next] == 0x0A { next = text.utf8.index(after: next) }
                start = next
                i = next
            } else {
                i = text.utf8.index(after: i)
            }
        }
        body(text[start..<end])
    }

    private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 }

    private static func leadingSpaces(_ bytes: [UInt8]) -> Int {
        var n = 0
        for b in bytes {
            if b == 0x20 { n += 1 } else if b == 0x09 { n += 4 } else { break }
        }
        return n
    }

    /// The 0-based line of the closing delimiter when the text starts with front matter, using the same
    /// rule as the preview (`splitFrontMatter` in preview.js): an opening `---`, a closing `---` or `...`,
    /// and a first non-blank line that looks like YAML. nil otherwise (then `---` is a rule or heading).
    static func frontMatterClosingLine(in text: String) -> Int? {
        var lines: [[UInt8]] = []
        var closing: Int?
        var index = -1
        var stop = false
        forEachLine(in: text) { line in
            guard !stop else { return }
            index += 1
            let bytes = Array(line.utf8)
            if index == 0 {
                if !isFrontMatterDelimiter(bytes, opening: true) { stop = true }
                return
            }
            if isFrontMatterDelimiter(bytes, opening: false) { closing = index; stop = true; return }
            lines.append(bytes)
        }
        guard let closing else { return nil }
        guard let first = lines.first(where: { !$0.allSatisfy(isSpace) }) else { return closing }
        let s = String(decoding: first, as: UTF8.self)
        let looksYAML = s.range(of: #"^\s*#"#, options: .regularExpression) != nil
            || s.range(of: #"^[A-Za-z0-9_"'\-][^\n]*?:(\s|$)"#, options: .regularExpression) != nil
            || s.range(of: #"^\s*-\s"#, options: .regularExpression) != nil
        return looksYAML ? closing : nil
    }

    private static func isFrontMatterDelimiter(_ bytes: [UInt8], opening: Bool) -> Bool {
        var b = bytes
        while let last = b.last, isSpace(last) { b.removeLast() }
        if b == Array("---".utf8) { return true }
        return !opening && b == Array("...".utf8)
    }

    /// (fence char, run length, remainder) for a line starting with ≥3 backticks or tildes (after ≤3 spaces).
    private static func fenceOpening(_ bytes: [UInt8]) -> (UInt8, Int, [UInt8])? {
        let indent = leadingSpaces(bytes)
        guard indent < 4, indent < bytes.count else { return nil }
        let start = bytes.firstIndex(where: { !isSpace($0) }) ?? bytes.count
        guard start < bytes.count else { return nil }
        let c = bytes[start]
        guard c == UInt8(ascii: "`") || c == UInt8(ascii: "~") else { return nil }
        var n = 0
        while start + n < bytes.count, bytes[start + n] == c { n += 1 }
        guard n >= 3 else { return nil }
        return (c, n, Array(bytes[(start + n)...]))
    }

    private static func parseATX(_ body: [UInt8]) -> (Int, String)? {
        var level = 0
        while level < body.count, body[level] == UInt8(ascii: "#") { level += 1 }
        guard (1...6).contains(level) else { return nil }
        if level < body.count, !isSpace(body[level]) { return nil }
        var rest = Array(body[level...])
        while let f = rest.first, isSpace(f) { rest.removeFirst() }
        while let l = rest.last, isSpace(l) { rest.removeLast() }
        // Closing sequence: trailing #s preceded by a space (or the whole content).
        var end = rest.count
        while end > 0, rest[end - 1] == UInt8(ascii: "#") { end -= 1 }
        if end < rest.count, end == 0 || isSpace(rest[end - 1]) {
            rest = Array(rest[..<end])
            while let l = rest.last, isSpace(l) { rest.removeLast() }
        }
        return (level, cleanTitle(String(decoding: rest, as: UTF8.self)))
    }

    private static func setextLevel(_ body: [UInt8]) -> Int? {
        var b = body
        while let last = b.last, isSpace(last) { b.removeLast() }
        guard let first = b.first, first == UInt8(ascii: "=") || first == UInt8(ascii: "-") else { return nil }
        guard b.allSatisfy({ $0 == first }) else { return nil }
        return first == UInt8(ascii: "=") ? 1 : 2
    }

    private static func isThematicBreak(_ body: [UInt8]) -> Bool {
        let marks = body.filter { !isSpace($0) }
        guard marks.count >= 3, let first = marks.first,
              first == UInt8(ascii: "-") || first == UInt8(ascii: "*") || first == UInt8(ascii: "_") else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static func isContainerStart(_ body: [UInt8]) -> Bool {
        guard let first = body.first else { return false }
        if first == UInt8(ascii: ">") { return true }
        if first == UInt8(ascii: "-") || first == UInt8(ascii: "*") || first == UInt8(ascii: "+") {
            return body.count == 1 || isSpace(body[1])
        }
        var digits = 0
        while digits < body.count, digits < 9, body[digits] >= 0x30, body[digits] <= 0x39 { digits += 1 }
        if digits > 0, digits < body.count, body[digits] == UInt8(ascii: ".") || body[digits] == UInt8(ascii: ")") {
            return digits + 1 == body.count || isSpace(body[digits + 1])
        }
        return false
    }

    private static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "center", "dd", "details", "dialog", "dir", "div", "dl", "dt",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr", "html",
        "li", "main", "nav", "ol", "p", "pre", "script", "section", "style", "summary", "table", "tbody", "td", "tfoot",
        "th", "thead", "tr", "ul", "iframe", "noscript", "textarea",
    ]

    private static func looksLikeHTMLBlock(_ body: [UInt8]) -> Bool {
        var i = 1
        if i < body.count, body[i] == UInt8(ascii: "/") { i += 1 }
        var name = ""
        while i < body.count {
            let c = body[i]
            let isLetter = (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)
            let isDigit = c >= 0x30 && c <= 0x39
            if isLetter || isDigit { name.append(Character(UnicodeScalar(c))) } else { break }
            i += 1
        }
        return blockTags.contains(name.lowercased())
    }

    /// Strips light inline markup so the sidebar shows readable text.
    static func cleanTitle(_ raw: String) -> String {
        var s = raw
        // [text](url) and ![alt](url) → text / alt
        if s.contains("](") || s.contains("][") {
            var out = ""
            var i = s.startIndex
            while i < s.endIndex {
                let c = s[i]
                if c == "!", s.index(after: i) < s.endIndex, s[s.index(after: i)] == "[" {
                    i = s.index(after: i)
                    continue
                }
                if c == "[" , let close = s[i...].firstIndex(of: "]") {
                    let afterClose = s.index(after: close)
                    if afterClose < s.endIndex, s[afterClose] == "(" || s[afterClose] == "[",
                       let end = s[afterClose...].firstIndex(of: s[afterClose] == "(" ? ")" : "]") {
                        out += s[s.index(after: i)..<close]
                        i = s.index(after: end)
                        continue
                    }
                }
                out.append(c)
                i = s.index(after: i)
            }
            s = out
        }
        for marker in ["**", "__", "~~", "`", "*"] { s = s.replacingOccurrences(of: marker, with: "") }
        // Backslash escapes.
        var unescaped = ""
        var escaping = false
        for ch in s {
            if escaping { unescaped.append(ch); escaping = false } else if ch == "\\" { escaping = true } else { unescaped.append(ch) }
        }
        if escaping { unescaped.append("\\") }
        return unescaped.trimmingCharacters(in: .whitespaces)
    }
}
