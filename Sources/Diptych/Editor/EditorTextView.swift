import AppKit
import DiptychCore

/// The editor's text view: Markdown-aware Return, Tab and ⌘B / ⌘I.
///
/// All edits go through `shouldChangeText` / `didChangeText` (directly or via `insertText`), so they
/// register undo on the text view's undo manager, fire `textDidChange`, and are coalesced like typing.
@MainActor
final class EditorTextView: NSTextView {
    /// Paints fenced code blocks as full-width bands (one rounded rect per contiguous block) behind
    /// the text, instead of per-glyph backgrounds that stop at each line's last character.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return }
        let origin = textContainerOrigin
        let visibleGlyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let visibleChars = layoutManager.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        guard visibleChars.length > 0 else { return }
        let inset: CGFloat = 6
        let x = origin.x + textContainer.lineFragmentPadding - inset
        let width = textContainer.size.width - 2 * textContainer.lineFragmentPadding + 2 * inset
        var bands: [(top: CGFloat, bottom: CGFloat)] = []
        storage.enumerateAttribute(.diptychCodeBlock, in: visibleChars) { value, range, _ in
            guard value != nil else { return }
            // Extend to whole lines so the band covers each line's full height.
            let lines = (storage.string as NSString).lineRange(for: range)
            let glyphs = layoutManager.glyphRange(forCharacterRange: lines, actualCharacterRange: nil)
            var top = CGFloat.greatestFiniteMagnitude, bottom = -CGFloat.greatestFiniteMagnitude
            layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, _, _ in
                top = min(top, fragment.minY); bottom = max(bottom, fragment.maxY)
            }
            guard top < bottom else { return }
            // Runs of one block can be split (e.g. by newlines no token covers): merge touching bands.
            if let last = bands.last, top <= last.bottom + 0.5 {
                bands[bands.count - 1].bottom = max(last.bottom, bottom)
            } else {
                bands.append((top, bottom))
            }
        }
        SyntaxStyler.codeBackground.setFill()
        for band in bands {
            let r = NSRect(x: x, y: origin.y + band.top, width: width, height: band.bottom - band.top)
            NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        }
    }

    static let indentWidth = 4

    /// Block state of the line containing a UTF-16 offset; lets Return behave plainly inside code.
    var lineStateProvider: ((Int) -> MarkdownLineState)?

    // MARK: Return

    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length == 0 else { super.insertNewline(sender); return }
        let ns = string as NSString
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: sel)
        let line = ns.substring(with: NSRange(location: start, length: contentsEnd - start))
        let cursor = min(sel.location, contentsEnd) - start

        if let state = lineStateProvider?(sel.location), state != .normal {
            // Code or front matter: keep indentation only.
            let indent = String(line.prefix { $0 == " " || $0 == "\t" })
            if indent.isEmpty || cursor < indent.utf16.count {
                super.insertNewline(sender)
            } else {
                insertText("\n" + indent, replacementRange: sel)
            }
            return
        }

        switch ListContinuation.action(forLine: line, cursor: cursor) {
        case .none:
            super.insertNewline(sender)
        case .insert(let text):
            insertText(text, replacementRange: sel)
        case .endList(let length, let replacement):
            breakUndoCoalescing()
            apply(TextEdit(range: NSRange(location: start, length: length), replacement: replacement,
                           selection: NSRange(location: start + replacement.utf16.count, length: 0)))
            breakUndoCoalescing()
        }
    }

    // MARK: Tab

    override func insertTab(_ sender: Any?) {
        let sel = selectedRange()
        let ns = string as NSString
        if sel.length > 0, ns.substring(with: sel).contains(where: \.isNewline) {
            indentSelectedLines(by: 1)
        } else {
            insertText(String(repeating: " ", count: Self.indentWidth), replacementRange: sel)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        indentSelectedLines(by: -1)
    }

    private func indentSelectedLines(by direction: Int) {
        let ns = string as NSString
        let sel = selectedRange()
        let lines = ns.lineRange(for: sel)
        let selEnd = sel.location + sel.length
        var result = ""
        var newStart = sel.location
        var newEnd = selEnd
        var shift = 0
        var changed = false
        var pos = lines.location
        let endPos = NSMaxRange(lines)
        repeat {
            var s = 0, e = 0, ce = 0
            ns.getLineStart(&s, end: &e, contentsEnd: &ce, for: NSRange(location: pos, length: 0))
            let content = ns.substring(with: NSRange(location: s, length: ce - s))
            let terminator = ns.substring(with: NSRange(location: ce, length: e - ce))
            let new = reindented(content, direction: direction)
            let delta = new.utf16.count - content.utf16.count
            if delta != 0 { changed = true }
            func mapped(_ p: Int) -> Int {
                let offset = p - s
                return s + shift + (offset == 0 ? 0 : max(0, offset + delta))
            }
            if sel.location >= s && sel.location < max(e, s + 1) { newStart = mapped(sel.location) }
            if sel.length == 0 {
                newEnd = newStart
            } else if selEnd > s && selEnd <= e {
                newEnd = mapped(selEnd)
            }
            shift += delta
            result += new + terminator
            if e <= pos { break }
            pos = e
        } while pos < endPos
        guard changed else { return }
        apply(TextEdit(range: lines, replacement: result,
                       selection: NSRange(location: newStart, length: max(0, newEnd - newStart))))
    }

    private func reindented(_ line: String, direction: Int) -> String {
        if direction > 0 {
            return line.trimmingCharacters(in: .whitespaces).isEmpty ? line : String(repeating: " ", count: Self.indentWidth) + line
        }
        let u = Array(line.utf16)
        var remove = 0
        if u.first == 0x09 { remove = 1 } else {
            while remove < Self.indentWidth, remove < u.count, u[remove] == 0x20 { remove += 1 }
        }
        return String(decoding: u[remove...], as: UTF16.self)
    }

    // MARK: Bold / italic

    @objc func toggleBold(_ sender: Any?) { toggleWrap("**") }
    @objc func toggleItalic(_ sender: Any?) { toggleWrap("*") }

    func toggleWrap(_ marker: String) {
        breakUndoCoalescing()
        apply(EmphasisToggle.edit(marker: marker, in: string, selection: selectedRange()))
        breakUndoCoalescing()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let key = event.charactersIgnoringModifiers {
            if key == "b" { toggleBold(nil); return true }
            if key == "i" { toggleItalic(nil); return true }
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Editing primitive

    /// Replaces text and selection as one undoable change.
    func apply(_ edit: TextEdit) {
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        setSelectedRange(edit.selection)
    }
}
