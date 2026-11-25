import AppKit
import DiptychCore

/// Owns the editor pane: an `NSScrollView` hosting a TextKit 1 `EditorTextView`.
///
/// TextKit 1 is used deliberately (see `init`): line geometry comes straight from `NSLayoutManager`, and
/// non-contiguous layout lets a 1 MB document open and scroll without laying out everything.
///
/// Undo: edits made through the text view register on the text view's `undoManager`, which in a window
/// is the window's (the document's) undo manager. Programmatic changes (`setText`, syntax styling) write
/// to the text storage directly and never register undo or fire `textDidChange`.
@MainActor
final class EditorController: NSObject, EditorScrolling, NSTextViewDelegate, NSTextStorageDelegate {
    /// Set by WindowModel. Report user-driven scrolls only.
    weak var sync: PaneSyncing?
    /// Called on every user edit with the full new text. Not called by `setText`.
    var onTextChange: ((String) -> Void)?
    /// v1.1: called when the selection changes (for the status bar). Workstream E calls it.
    var onSelectionChange: ((NSRange) -> Void)?
    /// v1.1: the document's file URL, set by WindowModel; nil when untitled. Used to save pasted images.
    var documentURL: URL?

    /// The view to place in the split (an NSScrollView containing the text view).
    let view: NSScrollView

    let textView: EditorTextView
    private let layoutManager: NSLayoutManager
    private let textContainer: NSTextContainer
    private let storage: NSTextStorage
    private let styler: SyntaxStyler
    private let clipView: NSClipView

    // Text analysis cache. Invalidated by every character edit.
    private var cachedAnalysis: MarkdownAnalysis?
    private var lastStates: [MarkdownLineState] = []
    /// Union of character edits not yet restyled, in current coordinates.
    private var dirtyRange: NSRange?
    /// Large documents: the single span that is currently styled.
    private var styledRange: NSRange?

    private var hasLoadedText = false
    /// True while `showMirroredSelection` changes the selection, so that change is not mirrored back.
    private(set) var isApplyingMirroredSelection = false
    private var isProgrammaticScroll = false
    private var lastClipY: CGFloat = 0
    private var visibleStyleTask: Task<Void, Never>?

    /// Documents above this many UTF-16 units are styled around the visible range only.
    nonisolated static let largeDocumentThreshold = 200_000
    /// Extra characters styled on each side of the visible range in large documents.
    nonisolated static let styleMargin = 20_000
    private static let styleDebounce: Duration = .milliseconds(50)

    override init() {
        // TextKit 1: `characterIndex(for:)` / `lineFragmentRect(forGlyphAt:)` give exact, cheap line
        // geometry, and non-contiguous layout keeps huge documents fast. TextKit 2 would need viewport
        // fragment enumeration for the same, with estimated heights outside the viewport.
        let tv = EditorTextView(usingTextLayoutManager: false)
        textView = tv
        layoutManager = tv.layoutManager!
        textContainer = tv.textContainer!
        storage = tv.textStorage!
        styler = SyntaxStyler(fontSize: 14)

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        view = scroll
        clipView = scroll.contentView

        super.init()

        let contentSize = scroll.contentSize
        tv.frame = NSRect(origin: .zero, size: contentSize)
        tv.minSize = NSSize(width: 0, height: contentSize.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        textContainer.widthTracksTextView = true
        textContainer.containerSize = NSSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textContainer.lineFragmentPadding = 6
        layoutManager.allowsNonContiguousLayout = true

        tv.textContainerInset = NSSize(width: 14, height: 12)
        tv.drawsBackground = true
        tv.backgroundColor = .textBackgroundColor
        tv.insertionPointColor = .labelColor
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.smartInsertDeleteEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.font = styler.baseFont
        tv.textColor = .labelColor
        tv.defaultParagraphStyle = styler.baseAttributes[.paragraphStyle] as? NSParagraphStyle
        tv.typingAttributes = styler.baseAttributes
        tv.setAccessibilityLabel("Markdown editor")
        tv.delegate = self
        tv.lineStateProvider = { [weak self] offset in self?.lineState(at: offset) ?? .normal }
        tv.documentURLProvider = { [weak self] in self?.documentURL }
        tv.registerForDraggedTypes(tv.acceptableDragTypes)
        storage.delegate = self

        scroll.documentView = tv

        clipView.postsBoundsChangedNotifications = true
        clipView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification, object: clipView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipFrameDidChange(_:)),
            name: NSView.frameDidChangeNotification, object: clipView)
    }

    // MARK: - Contract surface

    var text: String { textView.string }

    /// Replace the text from outside (open, revert). No-op if unchanged. Only the differing middle is
    /// replaced, so selection and scroll position survive as well as they can. Fires no `onTextChange`,
    /// registers no undo, and clears the undo stack unless `clearingUndo` is false (used when the
    /// change itself came from an undo/redo of the document).
    func setText(_ newText: String, clearingUndo: Bool = true) {
        let first = !hasLoadedText
        hasLoadedText = true
        let current = storage.string
        guard newText != current else { return }

        let top = first ? SourcePosition.top : currentTopPosition()
        let oldSelection = textView.selectedRange()

        let oldUnits = Array(current.utf16)
        let newUnits = Array(newText.utf16)
        var prefix = 0
        let common = min(oldUnits.count, newUnits.count)
        while prefix < common, oldUnits[prefix] == newUnits[prefix] { prefix += 1 }
        if prefix > 0, UTF16.isLeadSurrogate(oldUnits[prefix - 1]) { prefix -= 1 }
        var suffix = 0
        while suffix < common - prefix, oldUnits[oldUnits.count - 1 - suffix] == newUnits[newUnits.count - 1 - suffix] { suffix += 1 }
        if suffix > 0, UTF16.isTrailSurrogate(oldUnits[oldUnits.count - suffix]) { suffix -= 1 }

        let replaced = NSRange(location: prefix, length: oldUnits.count - prefix - suffix)
        let replacement = String(decoding: newUnits[prefix..<(newUnits.count - suffix)], as: UTF16.self)

        storage.beginEditing()
        storage.replaceCharacters(in: replaced, with: NSAttributedString(string: replacement, attributes: styler.baseAttributes))
        storage.endEditing()
        restyleDirty()

        let length = storage.length
        if first {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
        } else {
            let loc = min(oldSelection.location, length)
            textView.setSelectedRange(NSRange(location: loc, length: min(oldSelection.length, length - loc)))
        }
        textView.typingAttributes = styler.baseAttributes

        if first || clearingUndo { clearUndoHistory() }
        if !first, abs(currentTopPosition().line - top.line) > 0.001 { scroll(to: top) }
        if isLargeDocument { scheduleVisibleStyle() }
    }

    func setFontSize(_ size: CGFloat) {
        guard size != styler.fontSize else { return }
        let top = hasLoadedText ? currentTopPosition() : .top
        styler.setFontSize(size)
        textView.font = styler.baseFont  // plain-text mode: re-fonts the whole storage (then restyled below)
        textView.defaultParagraphStyle = styler.baseAttributes[.paragraphStyle] as? NSParagraphStyle
        textView.typingAttributes = styler.baseAttributes
        styledRange = nil
        storage.beginEditing()
        storage.addAttributes(styler.baseAttributes, range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
        if isLargeDocument {
            styleVisibleRange()
        } else if storage.length > 0 {
            restyle(NSRange(location: 0, length: storage.length), analysis: analysis())
        }
        if hasLoadedText { scroll(to: top) }
    }

    /// False for locked / read-only documents, so edits can't silently go nowhere.
    func setEditable(_ editable: Bool) {
        textView.isEditable = editable
    }

    func setSpellChecking(_ enabled: Bool) {
        textView.isContinuousSpellCheckingEnabled = enabled
    }

    func setAutoPair(_ enabled: Bool) {
        textView.autoPairEnabled = enabled
    }

    func focus() { textView.window?.makeFirstResponder(textView) }

    /// Split view: shows a selection made in the preview. Selects `range` (clamped) without taking focus
    /// or scrolling; an empty range is drawn as a caret until the editor is focused again. Selection
    /// observers can tell this change apart through `isApplyingMirroredSelection`.
    func showMirroredSelection(_ range: NSRange) {
        let length = storage.length
        let location = min(max(range.location, 0), length)
        let clamped = NSRange(location: location, length: min(max(range.length, 0), length - location))
        isApplyingMirroredSelection = true
        defer { isApplyingMirroredSelection = false }
        if textView.selectedRange() != clamped { textView.setSelectedRange(clamped) }
        textView.showsMirroredCaret = clamped.length == 0
    }

    /// Stops drawing the mirrored caret (leaving Split view).
    func hideMirroredCaret() { textView.showsMirroredCaret = false }

    /// Wraps the selection in `**`, or unwraps it. Also reachable as ⌘B while the editor has focus.
    func toggleBold() { textView.toggleBold(nil) }
    /// Wraps the selection in `*`, or unwraps it. Also reachable as ⌘I while the editor has focus.
    func toggleItalic() { textView.toggleItalic(nil) }

    // MARK: - Scroll geometry

    /// The fractional 0-based source line at the top of the visible area. No side effects.
    func currentTopPosition() -> SourcePosition {
        guard storage.length > 0 else { return .top }
        let originY = textView.textContainerOrigin.y
        let y = clipView.bounds.origin.y - originY  // in text container coordinates
        guard y > 0.5 else { return .top }
        let index = analysis().lineIndex
        let point = NSPoint(x: textContainer.lineFragmentPadding, y: y)
        let char = layoutManager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        // The point lookup can land on a neighbouring line (it snaps an empty line's point to the
        // next line's start), so settle on the line whose fragments actually contain `y`.
        var line = index.line(containing: char)
        var geometry = lineGeometry(line, index)
        for _ in 0..<4 {
            guard let g = geometry else { break }
            if y < g.top, line > 0 {
                line -= 1
            } else if y >= g.bottom, line < index.lineCount - 1 {
                line += 1
            } else {
                break
            }
            geometry = lineGeometry(line, index)
        }
        guard let g = geometry else { return SourcePosition(line: Double(line)) }
        let height = g.bottom - g.top
        let fraction = height > 0.5 ? min(max((y - g.top) / height, 0), 1) : 0
        // Never report a full line: the next line would own that position.
        return SourcePosition(line: Double(line) + min(Double(fraction), 0.999999))
    }

    /// Scroll so `position` sits at the top of the visible area. Does not report back to `sync`.
    func scroll(to position: SourcePosition) {
        let index = analysis().lineIndex
        let originY = textView.textContainerOrigin.y
        var targetY = originY
        /// Real bottom (view coordinates) of the target line, from actual layout.
        var lineBottom: CGFloat = 0
        let isLastLine = index.lineCount > 0 && position.line >= Double(index.lineCount - 1)
        if storage.length > 0 || position.line > 0 {
            let line = min(Int(position.line.rounded(.down)), index.lineCount - 1)
            if let g = lineGeometry(line, index) {
                let fraction = line == Int(position.line.rounded(.down)) ? position.line - Double(line) : 0
                targetY = originY + g.top + CGFloat(fraction) * (g.bottom - g.top)
                lineBottom = originY + g.bottom + textView.textContainerInset.height
            }
        }
        // First line sits at the very top, so the inset above it stays when scrolled to line 0.
        if position.line <= 0 { targetY = 0 }
        // At/after the last line (the preview is scrolled to its very bottom): go to the true end.
        // Non-contiguous layout only *estimates* the height of text not yet laid out, and the text
        // view keeps resetting its frame to that estimate, so a clamp would stop short (~1 screen).
        // Lay out the whole text once (cached afterwards) so the frame is the real height.
        if isLastLine {
            layoutManager.ensureLayout(for: textContainer)
            targetY = max(0, max(textView.frame.height, lineBottom) - clipView.bounds.height)
        }
        isProgrammaticScroll = true
        let constrained = clipView.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: targetY), size: clipView.bounds.size))
        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: constrained.origin.y))
        view.reflectScrolledClipView(clipView)
        lastClipY = clipView.bounds.origin.y
        // Bounds notifications arrive synchronously; clear after the current turn to also cover any
        // trailing layout-driven adjustments.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.isProgrammaticScroll = false }
        }
    }

    /// Top and bottom (text container coordinates) of all fragments of a source line, forcing layout of
    /// just that area.
    private func lineGeometry(_ line: Int, _ index: LineIndex) -> (top: CGFloat, bottom: CGFloat)? {
        let range = index.range(ofLine: line)
        if range.length == 0 {
            // Empty last line (after a trailing newline) or an empty document. The extra line fragment
            // only exists once the end of the text has been laid out (layout is non-contiguous).
            // Measure from the last character's real line fragment: the extra line fragment and
            // usedRect are only estimates until the whole text has been laid out.
            if storage.length > 0 {
                let lastGlyph = layoutManager.glyphIndexForCharacter(at: storage.length - 1)
                let r = layoutManager.lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
                if r.height > 0 { return (r.maxY, r.maxY + r.height) }
            }
            let extra = layoutManager.extraLineFragmentRect
            if extra.height > 0 { return (extra.minY, extra.maxY) }
            let used = layoutManager.usedRect(for: textContainer)
            return (used.maxY, used.maxY + styler.baseFont.pointSize * 1.5)
        }
        let first = layoutManager.glyphIndexForCharacter(at: range.location)
        let last = layoutManager.glyphIndexForCharacter(at: range.location + range.length - 1)
        let r0 = layoutManager.lineFragmentRect(forGlyphAt: first, effectiveRange: nil)
        let r1 = layoutManager.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
        return (r0.minY, max(r1.maxY, r0.maxY))
    }

    @objc private func clipBoundsDidChange(_ note: Notification) {
        let y = clipView.bounds.origin.y
        let moved = abs(y - lastClipY) > 0.01
        lastClipY = y
        if isLargeDocument { scheduleVisibleStyle() }
        guard moved, !isProgrammaticScroll else { return }
        sync?.editorDidScroll(to: currentTopPosition())
    }

    @objc private func clipFrameDidChange(_ note: Notification) {
        if isLargeDocument { scheduleVisibleStyle() }
    }

    // MARK: - Analysis cache

    private var isLargeDocument: Bool { storage.length > Self.largeDocumentThreshold }

    func analysis() -> MarkdownAnalysis {
        if let cachedAnalysis { return cachedAnalysis }
        let ns = storage.mutableString
        let n = ns.length
        var units = [UInt16](repeating: 0, count: n)
        if n > 0 {
            units.withUnsafeMutableBufferPointer { ns.getCharacters($0.baseAddress!, range: NSRange(location: 0, length: n)) }
        }
        let a = MarkdownAnalysis(units: units)
        cachedAnalysis = a
        return a
    }

    private func lineState(at offset: Int) -> MarkdownLineState {
        let a = analysis()
        let l = a.lineIndex.line(containing: offset)
        return a.lineStates[l]
    }

    // MARK: - NSTextStorageDelegate

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated {
            noteEdit(editedRange, delta: delta)
        }
    }

    private func noteEdit(_ edited: NSRange, delta: Int) {
        cachedAnalysis = nil
        let oldEnd = NSMaxRange(edited) - delta
        if var d = dirtyRange {
            let newEnd = max(NSMaxRange(edited), d.location + d.length >= oldEnd ? d.location + d.length + delta : d.location + d.length)
            d.location = min(d.location, edited.location)
            d.length = max(0, newEnd - d.location)
            dirtyRange = d
        } else {
            dirtyRange = edited
        }
        if var r = styledRange {
            if oldEnd <= r.location {
                r.location += delta
                styledRange = r
            } else if edited.location >= NSMaxRange(r) {
                // after the styled span: unaffected
            } else if edited.location >= r.location, oldEnd <= NSMaxRange(r) {
                r.length += delta
                styledRange = r
            } else {
                styledRange = nil
            }
        }
    }

    // MARK: - NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        restyleDirty()
        onTextChange?(textView.string)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        onSelectionChange?(textView.selectedRange())
    }

    // MARK: - Styling

    /// Restyles the lines touched by pending edits, and any lines whose block state (fenced code, front
    /// matter) changed because of them. Skipped while an input method is composing; retried afterwards.
    private func restyleDirty() {
        guard let dirty = dirtyRange else { return }
        if textView.hasMarkedText() { return }
        dirtyRange = nil
        let n = storage.length
        let a = analysis()
        let index = a.lineIndex
        let states = a.lineStates

        // Lines of the edit, widened to the enclosing paragraph above (setext) and one line below.
        let firstEdited = index.line(containing: min(dirty.location, n))
        let lastEdited = index.line(containing: min(NSMaxRange(dirty), n))
        var lo = firstEdited
        var steps = 0
        while lo > 0, steps < 30, states[lo - 1] == .normal, index.contentRange(ofLine: lo - 1).length > 0 {
            lo -= 1
            steps += 1
        }
        var hi = min(lastEdited + 2, index.lineCount)

        // Lines whose block state changed.
        let old = lastStates
        var p = 0
        let common = min(old.count, states.count)
        while p < common, old[p] == states[p] { p += 1 }
        var sfx = 0
        while sfx < common - p, old[old.count - 1 - sfx] == states[states.count - 1 - sfx] { sfx += 1 }
        let diffEnd = states.count - sfx
        if p < diffEnd {
            lo = min(lo, p)
            hi = max(hi, diffEnd)
        }
        lastStates = states

        var range = index.range(ofLines: lo..<hi)
        if isLargeDocument {
            let target = visibleTarget(index)
            let clipped = NSIntersectionRange(range, target)
            if NSMaxRange(range) > NSMaxRange(clipped) || range.location < clipped.location {
                // Part of the change lies outside the styled window: those parts restyle when scrolled to.
                styledRange = nil
            }
            range = clipped
            if range.length == 0 { range = index.range(ofLine: min(lastEdited, index.lineCount - 1)) }
        }
        restyle(range, analysis: a)
        if textView.selectedRange().length == 0 { textView.typingAttributes = styler.baseAttributes }
    }

    /// Applies tokens to the whole lines covering `range`.
    private func restyle(_ range: NSRange, analysis a: MarkdownAnalysis) {
        let index = a.lineIndex
        let firstLine = index.line(containing: range.location)
        let lastLine = index.line(containing: max(range.location, NSMaxRange(range) - 1))
        let full = index.range(ofLines: firstLine..<(lastLine + 1))
        let tokens = a.tokens(inLines: firstLine..<(lastLine + 1))
        storage.beginEditing()
        styler.apply(tokens, in: full, storage: storage)
        storage.endEditing()
    }

    // MARK: Large documents

    /// Visible characters plus a margin, aligned to whole lines.
    private func visibleTarget(_ index: LineIndex) -> NSRange {
        let n = storage.length
        var visible = NSRange(location: 0, length: min(n, Self.styleMargin))
        let bounds = clipView.bounds
        if bounds.height > 1, n > 0 {
            let origin = textView.textContainerOrigin
            let rect = bounds.offsetBy(dx: -origin.x, dy: -origin.y)
            let glyphs = layoutManager.glyphRange(forBoundingRect: rect, in: textContainer)
            visible = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        }
        let lo = max(0, visible.location - Self.styleMargin)
        let hi = min(n, NSMaxRange(visible) + Self.styleMargin)
        let firstLine = index.line(containing: lo)
        let lastLine = index.line(containing: hi)
        return index.range(ofLines: firstLine..<(lastLine + 1))
    }

    private func scheduleVisibleStyle() {
        visibleStyleTask?.cancel()
        visibleStyleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.styleDebounce)
            guard !Task.isCancelled else { return }
            self?.styleVisibleRange()
        }
    }

    /// Ensures the visible range (plus margin) is styled in a large document.
    private func styleVisibleRange() {
        guard isLargeDocument, storage.length > 0 else { return }
        if textView.hasMarkedText() { return }
        let a = analysis()
        let target = visibleTarget(a.lineIndex)
        let visibleOnly = NSIntersectionRange(target, NSRange(location: 0, length: storage.length))
        if let styled = styledRange, NSLocationInRange(visibleOnly.location, styled),
           NSMaxRange(visibleOnly) <= NSMaxRange(styled) {
            // Already covered. Top up if the viewport is nearing the edge of the styled span.
            let slack = Self.styleMargin / 2
            if visibleOnly.location - styled.location > slack || styled.location == 0,
               NSMaxRange(styled) - NSMaxRange(visibleOnly) > slack || NSMaxRange(styled) == storage.length {
                return
            }
        }
        lastStates = a.lineStates
        restyle(visibleOnly, analysis: a)
        if let styled = styledRange, NSIntersectionRange(styled, visibleOnly).length > 0
            || NSMaxRange(styled) == visibleOnly.location || NSMaxRange(visibleOnly) == styled.location {
            let lo = min(styled.location, visibleOnly.location)
            styledRange = NSRange(location: lo, length: max(NSMaxRange(styled), NSMaxRange(visibleOnly)) - lo)
        } else {
            styledRange = visibleOnly
        }
    }

    // MARK: - Undo

    /// The undo manager edits register on (the window's / document's).
    var undoManager: UndoManager? { textView.undoManager }

    /// Drops undo history that refers to text that no longer exists, so the first ⌘Z after loading a
    /// document can never undo into an empty (or stale) document.
    private func clearUndoHistory() {
        guard let undoManager = textView.undoManager else { return }
        // If the document's text changed *because of* an undo/redo (e.g. an undo action SwiftUI
        // registered for the document binding), clearing here would wipe the rest of the history.
        if undoManager.isUndoing || undoManager.isRedoing { return }
        undoManager.removeAllActions()
        textView.breakUndoCoalescing()
    }
}
