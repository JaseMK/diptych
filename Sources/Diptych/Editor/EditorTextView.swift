import AppKit
import DiptychCore

/// The editor's text view: Markdown-aware Return, Tab and ⌘B / ⌘I, link / heading / table commands, and
/// plain-text paste with URL-to-link and image handling.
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

    // MARK: Mirrored caret (Split view)

    /// Draws a caret where the preview's caret is while the editor is not the first responder (the real
    /// insertion point is only drawn while it is). Cleared when the editor becomes first responder.
    var showsMirroredCaret = false {
        didSet { if showsMirroredCaret != oldValue { invalidateMirroredCaret() } }
    }
    private var mirroredCaretRect: NSRect?

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if showsMirroredCaret { invalidateMirroredCaret() }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { showsMirroredCaret = false }
        return accepted
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsMirroredCaret, window?.firstResponder !== self, selectedRange().length == 0,
              let rect = mirroredCaretFrame(), rect.intersects(dirtyRect) else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.75).setFill()
        rect.fill()
    }

    /// Redraws where the mirrored caret was and where it is now.
    private func invalidateMirroredCaret() {
        if let old = mirroredCaretRect { setNeedsDisplay(old.insetBy(dx: -2, dy: -2)) }
        mirroredCaretRect = showsMirroredCaret ? mirroredCaretFrame() : nil
        if let new = mirroredCaretRect { setNeedsDisplay(new.insetBy(dx: -2, dy: -2)) }
    }

    /// The caret's frame (view coordinates) at the selection's location.
    private func mirroredCaretFrame() -> NSRect? {
        guard let layoutManager, let textContainer, let storage = textStorage else { return nil }
        let origin = textContainerOrigin
        let index = min(selectedRange().location, storage.length)
        let glyphs = layoutManager.numberOfGlyphs
        var x: CGFloat
        var line: NSRect
        if index >= storage.length, !layoutManager.extraLineFragmentRect.isEmpty || glyphs == 0 {
            // After a trailing newline, or an empty document: the extra line fragment.
            let extra = layoutManager.extraLineFragmentRect
            line = extra.isEmpty ? NSRect(x: 0, y: 0, width: 0, height: font?.boundingRectForFont.height ?? 16) : extra
            x = line.minX + textContainer.lineFragmentPadding
        } else if index >= storage.length {
            // After the last character, on its line.
            let last = layoutManager.glyphIndexForCharacter(at: storage.length - 1)
            line = layoutManager.lineFragmentUsedRect(forGlyphAt: last, effectiveRange: nil)
            x = layoutManager.boundingRect(forGlyphRange: NSRange(location: last, length: 1), in: textContainer).maxX
        } else {
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            line = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            x = fragment.minX + layoutManager.location(forGlyphAt: glyph).x
        }
        return NSRect(x: origin.x + x - 1, y: origin.y + line.minY, width: 2, height: max(line.height, 1)).integral
    }

    /// Block state of the line containing a UTF-16 offset; lets Return behave plainly inside code.
    var lineStateProvider: ((Int) -> MarkdownLineState)?
    /// The document's file URL (nil when untitled). Pasted and dropped images are saved beside it.
    var documentURLProvider: (() -> URL?)?

    // MARK: Auto-pairing and wrapping

    /// Setting "Auto-pair brackets and wrap selections".
    var autoPairEnabled = true

    /// Typed `(`, `[` and `` ` `` get their closer, typing the closer moves over it, and typing `*`, `_`,
    /// `` ` ``, `~`, `=`, `(` or `[` over a selection wraps it. Only real key presses are handled (not
    /// paste, drops or our own insertions), never while an input method is composing.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if autoPairEnabled, replacementRange.location == NSNotFound, handleAutoPair(typed: string) { return }
        super.insertText(string, replacementRange: replacementRange)
    }

    private func handleAutoPair(typed: Any) -> Bool {
        guard isEditable, !hasMarkedText(), selectedRanges.count == 1,
              let text = (typed as? String) ?? (typed as? NSAttributedString)?.string, text.count == 1,
              let event = NSApp.currentEvent, event.type == .keyDown,
              event.modifierFlags.intersection([.command, .control]).isEmpty,
              event.characters == text else { return false }
        let sel = selectedRange()
        guard let (lineText, start, state) = currentLine(for: sel) else { return false }
        guard let action = AutoPair.action(typing: text, line: lineText,
                                           selection: NSRange(location: sel.location - start, length: sel.length),
                                           lineState: state) else { return false }
        switch action.shifted(by: start) {
        case .moveCursor(let location):
            setSelectedRange(NSRange(location: location, length: 0))
        case .edit(let edit):
            if sel.length > 0 {
                applyUndoable(edit)
            } else {
                apply(edit)
                // A pair was inserted with the cursor between its characters: remember it for Backspace.
                if (edit.replacement as NSString).length == 2, edit.range.length == 0,
                   edit.selection.location == edit.range.location + 1 {
                    autoPair = (opener: edit.range.location, closer: edit.range.location + 1)
                }
            }
        }
        return true
    }

    /// The pair most recently auto-inserted, kept up to date while the user types between its characters
    /// and forgotten after any other edit. Backspace deletes both characters only for this pair, so an
    /// empty `()` the user typed or opened another way is deleted one character at a time.
    private var autoPair: (opener: Int, closer: Int)?

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard super.shouldChangeText(in: affectedCharRange, replacementString: replacementString) else { return false }
        if let pair = autoPair {
            if affectedCharRange.location > pair.opener, NSMaxRange(affectedCharRange) <= pair.closer {
                let delta = ((replacementString ?? "") as NSString).length - affectedCharRange.length
                autoPair = (pair.opener, pair.closer + delta)
            } else {
                autoPair = nil
            }
        }
        return true
    }

    /// Backspace between an auto-inserted pair deletes both characters.
    override func deleteBackward(_ sender: Any?) {
        let sel = selectedRange()
        if autoPairEnabled, isEditable, !hasMarkedText(), selectedRanges.count == 1, sel.length == 0, sel.location > 0,
           let pair = autoPair, pair.opener + 1 == sel.location, pair.closer == sel.location,
           let (lineText, start, state) = currentLine(for: sel),
           let edit = AutoPair.backspace(line: lineText, cursor: sel.location - start, lineState: state) {
            applyUndoable(TextEdit(range: NSRange(location: edit.range.location + start, length: edit.range.length),
                                   replacement: edit.replacement,
                                   selection: NSRange(location: edit.selection.location + start, length: 0)))
            return
        }
        super.deleteBackward(sender)
    }

    /// The line holding `sel` (without its terminator), its start offset and block state; nil when the
    /// selection leaves the line or the line is too long to be worth scanning on every keystroke.
    private func currentLine(for sel: NSRange) -> (String, Int, MarkdownLineState)? {
        let ns = string as NSString
        guard sel.location <= ns.length else { return nil }
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: sel.location, length: 0))
        guard NSMaxRange(sel) <= contentsEnd, contentsEnd - start <= 4000 else { return nil }
        return (ns.substring(with: NSRange(location: start, length: contentsEnd - start)), start,
                lineStateProvider?(sel.location) ?? .normal)
    }

    // MARK: Return

    override func insertNewline(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length == 0 else {
            // A selection inside one table row acts like Return at the end of that row.
            if (string as NSString).substring(with: (string as NSString).lineRange(for: sel)).contains("|"),
               applyTableAction({ TableNavigation.returnKey(in: $0, selection: sel) }) { return }
            super.insertNewline(sender)
            return
        }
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

        // Shift-Return: a line break inside the current item or quote, with no new marker.
        if let event = NSApp.currentEvent, event.type == .keyDown,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .shift {
            insertText(SoftBreak.hardBreak(forLineBeforeCursor: (line as NSString).substring(to: min(cursor, (line as NSString).length))), replacementRange: sel)
            return
        }

        // Return in a table row: a new row below (or leave the table from an empty last row).
        if line.contains("|"), applyTableAction({ TableNavigation.returnKey(in: $0, selection: sel) }) { return }

        // Return on a continuation line of a list item (after Shift-Return): start the next item.
        if cursor == (line as NSString).length,
           let item = SoftBreak.owningItem(ofContinuation: line, previousLines: linesAbove(lineStart: start)),
           case .insert(let text) = ListContinuation.action(forLine: item, cursor: item.utf16.count) {
            insertText(text, replacementRange: sel)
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

    /// Up to 50 lines above the line starting at `lineStart`, nearest first.
    private func linesAbove(lineStart: Int) -> [String] {
        let ns = string as NSString
        var result: [String] = []
        var end = lineStart
        while end > 0, result.count < 50 {
            var s = 0, e = 0, ce = 0
            ns.getLineStart(&s, end: &e, contentsEnd: &ce, for: NSRange(location: end - 1, length: 0))
            result.append(ns.substring(with: NSRange(location: s, length: ce - s)))
            end = s
        }
        return result
    }

    // MARK: Tab

    override func insertTab(_ sender: Any?) {
        let sel = selectedRange()
        let ns = string as NSString
        if tableTab(backward: false) { return }
        if sel.length > 0, ns.substring(with: sel).contains(where: \.isNewline) {
            indentSelectedLines(by: 1)
        } else if indentListItem(outdent: false) {
            return
        } else {
            insertText(String(repeating: " ", count: Self.indentWidth), replacementRange: sel)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        let sel = selectedRange()
        if tableTab(backward: true) { return }
        if sel.length > 0, (string as NSString).substring(with: sel).contains(where: \.isNewline) {
            indentSelectedLines(by: -1)
        } else if !indentListItem(outdent: true) {
            indentSelectedLines(by: -1)
        }
    }

    /// Tab / Shift-Tab with the selection inside one line of a table: moves between cells. False when it is
    /// not in a table (or the document is read-only), so the caller falls back to its normal behaviour.
    private func tableTab(backward: Bool) -> Bool {
        guard isEditable, !hasMarkedText() else { return false }
        let sel = selectedRange()
        let ns = string as NSString
        let line = ns.lineRange(for: sel)
        guard ns.substring(with: line).contains("|") else { return false }
        return applyTableAction { TableNavigation.tab(in: $0, selection: sel, backward: backward) }
    }

    /// Runs table logic on the whole text and applies its result (one undo step). False when it declines.
    private func applyTableAction(_ make: (String) -> TableNavigation.Action?) -> Bool {
        guard isEditable, !hasMarkedText(), let action = make(string) else { return false }
        switch action {
        case .select(let range):
            setSelectedRange(range)
            scrollRangeToVisible(range)
        case .edit(let edit):
            applyUndoable(edit)
            scrollRangeToVisible(selectedRange())
        }
        return true
    }

    /// Tab / Shift-Tab with the cursor (or a one-line selection) on a list item: indents or outdents the
    /// whole item and what is nested under it, keeping the cursor's place. Returns false when the line is
    /// not a list item (or is inside code), so the caller falls back to plain indentation. A list item
    /// that cannot be outdented further is still handled (nothing happens).
    private func indentListItem(outdent: Bool) -> Bool {
        guard isEditable else { return false }
        let sel = selectedRange()
        let ns = string as NSString
        var start = 0, end = 0, contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: sel.location, length: 0))
        guard NSMaxRange(sel) <= contentsEnd else { return false }
        if let state = lineStateProvider?(sel.location), state != .normal { return false }
        guard ListIndent.isListItem(ns.substring(with: NSRange(location: start, length: contentsEnd - start))) else { return false }
        if let edit = ListIndent.edit(in: string, selection: sel, outdent: outdent) { applyUndoable(edit) }
        return true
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

    // MARK: Link, heading, table

    /// ⌘K.
    func insertLinkAtSelection() {
        guard isEditable else { NSSound.beep(); return }
        let clip = NSPasteboard.general.string(forType: .string)
        applyUndoable(LinkEditing.insertLink(in: string, selection: selectedRange(), pasteboard: clip))
    }

    /// ⌥⌘0–6.
    func setHeading(level: Int) {
        guard isEditable else { NSSound.beep(); return }
        guard let edit = HeadingEditing.setLevel(level, in: string, selection: selectedRange()) else { return }
        applyUndoable(edit)
    }

    /// ⌃⌘T. False (and a beep) when the cursor is not in a table, or the document is read-only.
    func tidyTableAroundCursor() -> Bool {
        guard isEditable, let edit = TableFormatter.tidy(text: string, cursor: selectedRange().location) else {
            NSSound.beep()
            return false
        }
        if (string as NSString).substring(with: edit.range) == edit.replacement {
            setSelectedRange(edit.selection)
        } else {
            applyUndoable(edit)
        }
        return true
    }

    // MARK: Paste

    /// Always plain text. A single URL pasted over a selection (outside code) makes a link; a bitmap
    /// (with no text alongside) is saved next to the document and inserted as an image.
    /// The text is inserted directly rather than through AppKit's pasteAsPlainText.
    override func paste(_ sender: Any?) {
        guard isEditable else { NSSound.beep(); return }
        let pasteboard = NSPasteboard.general
        if let text = pasteboard.string(forType: .string) {
            if let edit = linkEditForPaste(text) {
                applyUndoable(edit)
            } else {
                insertSnippet(text, replacing: selectedRange())
            }
            return
        }
        if let png = EditorMedia.pngData(from: pasteboard) {
            guard let documentURL = documentURLProvider?() else {
                EditorMedia.presentSaveFirst(in: window)
                return
            }
            do {
                let markdown = try EditorMedia.saveImage(png: png, documentURL: documentURL)
                insertSnippet(markdown, replacing: selectedRange())
            } catch {
                EditorMedia.present(error: error, in: window)
            }
            return
        }
        NSSound.beep()
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string, .png, .tiff] }

    /// Paste items are enabled when the editor is editable and the pasteboard holds text or a bitmap.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(paste(_:)), #selector(pasteAsPlainText(_:)), #selector(pasteAsRichText(_:)):
            return isEditable && NSPasteboard.general.availableType(from: [.string, .png, .tiff]) != nil
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    private func linkEditForPaste(_ pasted: String) -> TextEdit? {
        let sel = selectedRange()
        guard sel.length > 0 else { return nil }
        if let state = lineStateProvider?(sel.location), state != .normal { return nil }
        return LinkEditing.linkOverSelection(in: string, selection: sel, pasted: pasted)
    }

    /// Inserts `markdown` at `range` and puts the cursor after it, as one undo step.
    /// Scrolls the cursor into view afterwards, as AppKit's own paste does: a long paste near the bottom
    /// would otherwise leave the cursor off screen.
    private func insertSnippet(_ markdown: String, replacing range: NSRange) {
        applyUndoable(TextEdit(range: range, replacement: markdown,
                               selection: NSRange(location: range.location + markdown.utf16.count, length: 0)))
        scrollRangeToVisible(selectedRange())
    }

    // MARK: Drop

    /// What NSTextView accepts, minus bitmaps (it would try to embed them), plus file URLs.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes.filter { $0 != .png && $0 != .tiff && $0 != .fileURL } + [.fileURL]
    }

    private func droppedFiles(_ sender: NSDraggingInfo) -> [URL]? {
        let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard let urls, !urls.isEmpty else { return nil }
        return urls
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isEditable, droppedFiles(sender) != nil else { return super.draggingEntered(sender) }
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isEditable, droppedFiles(sender) != nil else { return super.draggingUpdated(sender) }
        return .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isEditable, let files = droppedFiles(sender) else { return super.performDragOperation(sender) }
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        window?.makeFirstResponder(self)
        guard let documentURL = documentURLProvider?() else {
            EditorMedia.presentSaveFirst(in: window)
            return true
        }
        do {
            let markdown = try EditorMedia.markdown(forDropped: files, documentURL: documentURL)
            insertSnippet(markdown, replacing: NSRange(location: min(index, (string as NSString).length), length: 0))
        } catch {
            EditorMedia.present(error: error, in: window)
        }
        return true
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

    /// `apply`, set apart from typing on both sides so it is a single undo step.
    func applyUndoable(_ edit: TextEdit) {
        breakUndoCoalescing()
        apply(edit)
        breakUndoCoalescing()
    }

    /// Replaces text and selection as one undoable change.
    func apply(_ edit: TextEdit) {
        guard isEditable, shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        setSelectedRange(edit.selection)
    }
}
