import Foundation

/// Pure logic for Tab / Shift-Tab on a list item.
public enum ListIndent {
    public static let indentWidth = 4

    /// Whether `line` (without its terminator) is a list item: optional indentation, a bullet or number
    /// marker, then a space or the end of the line. Thematic breaks such as `- - -` are not items.
    public static func isListItem(_ line: String) -> Bool {
        let u = Array(line.utf16)
        let n = u.count
        var p = 0
        while p < n, u[p] == 0x20 || u[p] == 0x09 { p += 1 }
        guard p < n else { return false }
        var markerEnd = p
        let c = u[p]
        if c == 0x2D || c == 0x2B || c == 0x2A {
            markerEnd = p + 1
            // `* * *` and `- - -` are rules.
            let rest = u[markerEnd...].filter { $0 != 0x20 && $0 != 0x09 }
            if !rest.isEmpty, rest.allSatisfy({ $0 == c }) { return false }
        } else if c >= 0x30 && c <= 0x39 {
            var q = p
            while q < n, u[q] >= 0x30, u[q] <= 0x39 { q += 1 }
            guard q - p <= 9, q < n, u[q] == 0x2E || u[q] == 0x29 else { return false }
            markerEnd = q + 1
        } else {
            return false
        }
        return markerEnd == n || u[markerEnd] == 0x20 || u[markerEnd] == 0x09
    }

    /// Indents (or outdents) the list item on the line of `selection` together with the lines nested under
    /// it (the following lines that are indented deeper than the item, blank lines between them included).
    /// Indent adds four spaces (a tab if the item is tab-indented); outdent removes one tab or up to four
    /// spaces. The selection keeps its place in the text.
    ///
    /// Returns nil when the selection spans several lines, the line is not a list item, or an outdent has
    /// nothing to remove.
    public static func edit(in text: String, selection: NSRange, outdent: Bool) -> TextEdit? {
        let index = LineIndex(text)
        let units = Array(text.utf16)
        let n = units.count
        let sel = NSRange(location: min(max(selection.location, 0), n),
                          length: min(max(selection.length, 0), n - min(max(selection.location, 0), n)))
        let itemLine = index.line(containing: sel.location)
        guard index.line(containing: NSMaxRange(sel)) == itemLine else { return nil }

        func content(_ l: Int) -> [UInt16] {
            let r = index.contentRange(ofLine: l)
            return Array(units[r.location..<NSMaxRange(r)])
        }
        func isBlank(_ u: [UInt16]) -> Bool { u.allSatisfy { $0 == 0x20 || $0 == 0x09 } }
        /// Columns of leading whitespace (a tab counts as the indent width).
        func indentColumns(_ u: [UInt16]) -> Int {
            var cols = 0
            for c in u {
                if c == 0x20 { cols += 1 } else if c == 0x09 { cols += indentWidth } else { break }
            }
            return cols
        }

        let item = content(itemLine)
        guard isListItem(String(decoding: item, as: UTF16.self)) else { return nil }
        let itemIndent = indentColumns(item)

        // The item and everything nested under it.
        var lastLine = itemLine
        var l = itemLine + 1
        while l < index.lineCount {
            let u = content(l)
            if isBlank(u) { l += 1; continue }
            if indentColumns(u) > itemIndent { lastLine = l; l += 1 } else { break }
        }

        let usesTab = item.first == 0x09
        var removedFromItem = 0
        var removedTab = false
        if outdent {
            if item.first == 0x09 {
                removedFromItem = 1
                removedTab = true
            } else {
                while removedFromItem < indentWidth, removedFromItem < item.count, item[removedFromItem] == 0x20 { removedFromItem += 1 }
            }
            if removedFromItem == 0 { return nil }
        }
        let addition = usesTab ? "\t" : String(repeating: " ", count: indentWidth)

        var replacement = ""
        for line in itemLine...lastLine {
            let u = content(line)
            var out = u
            if !isBlank(u) {
                if !outdent {
                    out = Array(addition.utf16) + u
                } else if line != itemLine {
                    var remove = 0
                    if u.first == 0x09 {
                        remove = 1
                    } else {
                        let limit = removedTab ? indentWidth : removedFromItem
                        while remove < limit, remove < u.count, u[remove] == 0x20 { remove += 1 }
                    }
                    out = Array(u[remove...])
                } else {
                    out = Array(u[removedFromItem...])
                }
            }
            replacement += String(decoding: out, as: UTF16.self)
            if line < lastLine {
                replacement += String(decoding: units[index.contentEnds[line]..<index.lineStarts[line + 1]], as: UTF16.self)
            }
        }
        let start = index.lineStarts[itemLine]
        let end = index.contentEnds[lastLine]

        // Both ends of the selection are on the item's line.
        func map(_ p: Int) -> Int {
            if outdent { return p - min(removedFromItem, p - start) }
            return p + addition.utf16.count
        }
        let a = map(sel.location)
        let b = sel.length == 0 ? a : map(NSMaxRange(sel))
        return TextEdit(range: NSRange(location: start, length: end - start), replacement: replacement,
                        selection: NSRange(location: a, length: b - a))
    }
}
