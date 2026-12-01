// Owns the per-window controllers (PLAN.md §2, decision 5).
import SwiftUI
import AppKit
import QuartzCore
import UniformTypeIdentifiers
import DiptychCore

@MainActor
final class WindowModel: ObservableObject {
    let editor = EditorController()
    let preview = PreviewController()
    let sync = PaneSync()
    let info = DocumentInfo()
    private let fileWatcher = FileWatcher()

    @Published var viewMode: ViewMode = .split
    /// The preview blocked remote content (enables View ▸ Load Remote Content; PLAN.md §11.2).
    @Published private(set) var hasBlockedRemoteContent = false
    /// Outline sidebar shown (`.all`) or collapsed (`.detailOnly`).
    @Published var columnVisibility: NavigationSplitViewVisibility =
        (UserDefaults.standard.object(forKey: Preferences.showOutline) as? Bool ?? Preferences.showOutlineDefault) ? .all : .detailOnly

    /// Outline width saving (see `ContentView.rememberOutlineWidth`): the pending save, and the width
    /// saved before the sidebar was last held at its minimum.
    var pendingOutlineWidthSave: DispatchWorkItem?
    var outlineWidthBeforeMinimum: Double?

    @Published private(set) var fileURL: URL?
    /// The Files sidebar's root folder (PLAN.md §12.2). Nil for an untitled document with no folder chosen.
    @Published private(set) var folderRoot: URL?
    /// The window this model's views are in, once they are in one.
    var window: NSWindow? { editor.view.window }
    private var findMirrorTimer: Timer?
    private var mirroredFindString: String?
    private var lastKnownText: String?
    private var textBinding: Binding<String>?

    init() {
        sync.editor = editor
        sync.preview = preview
        sync.editorTopPosition = { [weak editor] in editor?.currentTopPosition() ?? .top }
        editor.sync = sync
        preview.sync = sync
        editor.onTextChange = { [weak self] newText in
            guard let self else { return }
            self.lastKnownText = newText
            self.textBinding?.wrappedValue = newText
            self.preview.render(newText)
            self.scheduleDerivedUpdate(newText)
        }
        editor.onSelectionChange = { [weak self] range in
            self?.selectionChanged(range)
            self?.editorSelectionChanged()
        }
        preview.onSelectionReport = { [weak self] selection in self?.previewSelectionChanged(selection) }
        sync.onPositionChange = { [weak self] position in
            guard let self else { return }
            self.lastTopLine = position.line
            self.info.setTopLine(position.line)
        }
        sync.onPreviewRender = { [weak self] in
            // The first render proves the page is loaded: (re)apply the reading settings so they cannot
            // be lost if they were set before the page was ready.
            guard let self, !self.appliedSettingsAfterFirstRender else { return }
            self.appliedSettingsAfterFirstRender = true
            self.preview.setReadingSettings(self.readingSettings)
        }
        fileWatcher.onChange = { [weak self] in self?.externalFileChanged() }
        preview.remoteContent.onChange = { [weak self] blocked in self?.hasBlockedRemoteContent = blocked }
        FolderRoots.shared.register(self)
    }

    /// The Files tree for this window's root. Held here, not only by the tree view, so switching to the
    /// Outline tab keeps its expansion and its file-system watching for the session (PLAN.md §12.3).
    private var heldFileTree: FileTree?

    func fileTree(for root: URL) -> FileTree {
        if let held = heldFileTree, held.root.standardizedFileURL == root.standardizedFileURL { return held }
        let tree = FileTree.tree(for: root)
        heldFileTree = tree
        return tree
    }

    /// Sets this window's Files root (Choose Folder…, Set as Root, going up a level).
    func setFolderRoot(_ url: URL?) {
        guard url?.standardizedFileURL != folderRoot?.standardizedFileURL else { return }
        folderRoot = url
    }

    /// View ▸ Load Remote Content: this window only, until it closes.
    func loadRemoteContent() { preview.remoteContent.loadRemoteContent() }

    isolated deinit { findMirrorTimer?.invalidate() }

    private var lastTopLine: Double = 0
    private var appliedSettingsAfterFirstRender = false
    private(set) var readingSettings = ReadingSettings.default

    private var lastUndoRedoTime: CFTimeInterval = 0
    private var undoObservers: [NSObjectProtocol] = []

    private func observeUndoManager() {
        guard undoObservers.isEmpty, let um = editor.undoManager else { return }
        for name in [NSNotification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange,
                     .NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            undoObservers.append(NotificationCenter.default.addObserver(forName: name, object: um, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.lastUndoRedoTime = CACurrentMediaTime() }
            })
        }
    }

    /// Called once when the window appears.
    func attach(text: Binding<String>, fileURL: URL?, storedFolderRoot: URL?) {
        textBinding = text
        // The root handed over by the window that opened this file comes first, then the one this window
        // had last time (restored windows), then the recent roots and the file's folder (PLAN.md §12.2).
        // A restored root is kept even when it doesn't contain the file (it was chosen with Open Folder…),
        // as long as it still exists.
        if let pending = FolderRoots.shared.takePendingRoot(for: fileURL) {
            folderRoot = FolderRootPolicy.root(forFile: fileURL, inherited: pending,
                                               recentRoots: FolderRoots.shared.recentRoots)
        } else if let storedFolderRoot, FolderRootPolicy.folderExists(storedFolderRoot) {
            folderRoot = storedFolderRoot
        } else {
            folderRoot = FolderRootPolicy.root(forFile: fileURL, inherited: nil,
                                               recentRoots: FolderRoots.shared.recentRoots)
        }
        DispatchQueue.main.async { [weak self] in self?.observeUndoManager() }   // the window exists by then
        lastKnownText = text.wrappedValue
        lastDiskText = fileURL == nil ? nil : text.wrappedValue
        self.fileURL = fileURL
        editor.documentURL = fileURL
        editor.setText(text.wrappedValue)
        preview.setDocumentURL(fileURL)
        preview.renderNow(text.wrappedValue)
        scheduleDerivedUpdate(text.wrappedValue, immediate: true)
        fileWatcher.watch(fileURL)
    }

    /// Called when the document text changes from outside the editor (revert, external reload, or an
    /// undo/redo action that SwiftUI registered for the document binding).
    func documentTextChanged(_ newText: String) {
        guard newText != lastKnownText else { return }
        lastKnownText = newText
        // SwiftUI delivers onChange after the undo/redo has finished, so check for a recent one rather
        // than `isUndoing`; clearing the history then would wipe the rest of the undo stack.
        let fromUndoRedo = CACurrentMediaTime() - lastUndoRedoTime < 1.0
        editor.setText(newText, clearingUndo: !fromUndoRedo)
        preview.renderNow(newText)
        scheduleDerivedUpdate(newText, immediate: true)
    }

    func fileURLChanged(_ url: URL?) {
        let previous = fileURL
        fileURL = url
        if let url {
            if let root = folderRoot, let previous, !FolderRootPolicy.folderExists(root),
               let moved = FolderRootPolicy.movedRoot(root, file: previous, movedTo: url) {
                // The root folder was renamed or moved with this file in it: follow it (PLAN.md §12.7).
                FolderRoots.shared.recentRootMoved(from: root, to: moved)
                folderRoot = moved
            } else {
                // Saved for the first time, Save As or renamed: keep the root if the file is still inside it.
                folderRoot = FolderRootPolicy.root(forFile: url, inherited: folderRoot,
                                                   recentRoots: FolderRoots.shared.recentRoots)
            }
        }
        // An untitled document that was just saved: what is on disk is what the editor holds.
        if url != nil, lastDiskText == nil { lastDiskText = editor.text }
        editor.documentURL = url
        preview.setDocumentURL(url)
        fileWatcher.watch(url)
    }

    // MARK: Outline and status bar

    private var derivedTask: Task<Void, Never>?
    private var selectionTask: Task<Void, Never>?

    /// Recomputes the outline and word counts off the main thread, after typing settles.
    private func scheduleDerivedUpdate(_ text: String, immediate: Bool = false) {
        derivedTask?.cancel()
        derivedTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            let (entries, stats) = await Task.detached(priority: .userInitiated) {
                (Outline.entries(in: text), TextStats.compute(text))
            }.value
            guard !Task.isCancelled, let self else { return }
            self.info.setOutline(entries, topLine: self.lastTopLine)
            self.info.setStats(stats)
        }
    }

    private func selectionChanged(_ range: NSRange) {
        selectionTask?.cancel()
        guard range.length > 0 else {
            selectionTask = nil
            info.setSelection(nil)
            return
        }
        selectionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            let selected = self.editor.selectedText
            guard !selected.isEmpty else { self.info.setSelection(nil); return }
            let stats = await Task.detached(priority: .userInitiated) { TextStats.compute(selected) }.value
            guard !Task.isCancelled else { return }
            self.info.setSelection(stats)
        }
    }

    /// Outline click: both panes go to the heading, in every view mode.
    func jumpToHeading(_ entry: OutlineEntry) {
        let line = entry.line
        if pendingRestore != nil { pendingRestore = (SourcePosition(line: Double(line)), true) }
        lastTopLine = Double(line)
        sync.jump(to: SourcePosition(line: Double(line))) { editor.goToLine(line) }
    }

    // MARK: External changes

    /// The file changed on disk. `DocumentGroup` does not reload by itself, so revert the document to
    /// the new contents, but only when nothing would be lost: the document has no unsaved edits and the
    /// editor has nothing the document does not know about. A missing or unreadable file is ignored.
    private func externalFileChanged() {
        Task { @MainActor [weak self] in await self?.reloadIfSafe() }
    }

    /// Line endings differ between what the editor holds (bare LF from typing) and what a save writes
    /// (the file's own style), so compare texts with line endings normalised.
    private static func normalisedLines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func fileSignature(_ url: URL) -> (Int, Date)? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let date = values.contentModificationDate else { return nil }
        return (size, date)
    }

    /// The text last known to be in the file on disk (at open, after our saves, after a reload).
    private var lastDiskText: String?

    private func reloadIfSafe(attempt: Int = 0) async {
        guard let window = editor.view.window,
              let document = NSDocumentController.shared.document(for: window),
              let url = document.fileURL,
              // The watcher follows the path; only reload if that is still this document's file.
              url.standardizedFileURL == fileURL?.standardizedFileURL,
              !document.isDocumentEdited,
              editor.text == (lastKnownText ?? editor.text),
              let before = Self.fileSignature(url) else { return }
        // Don't load a file that is still being written: wait until size and date stop changing.
        try? await Task.sleep(for: .milliseconds(200))
        guard let after = Self.fileSignature(url) else { return }
        if before != after {
            if attempt < 20 { await reloadIfSafe(attempt: attempt + 1) }
            return
        }
        guard !document.isDocumentEdited, let data = try? Data(contentsOf: url) else { return }
        let decoded = TextDecoding.decode(data)
        let onDisk = Self.normalisedLines(decoded.text)
        let inEditor = Self.normalisedLines(editor.text)
        // Our own save (or autosave), or no real change: remember what is on disk now.
        if onDisk == inEditor {
            lastDiskText = decoded.text
            return
        }
        // Second guard, independent of NSDocument's edited flag (which some edit paths, such as text
        // inserted through accessibility, never set): only replace text that matches what was last on
        // disk, so nothing that exists only in the editor can be lost.
        guard let lastDiskText, inEditor == Self.normalisedLines(lastDiskText) else { return }
        do {
            try document.revert(toContentsOf: url, ofType: document.fileType ?? UTType.markdown.identifier)
            self.lastDiskText = decoded.text
        } catch {
            NSLog("Diptych: could not reload \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    // MARK: Reading settings

    func applyReadingSettings(_ settings: ReadingSettings) {
        readingSettings = settings
        preview.setReadingSettings(settings)
    }

    // MARK: Preferences

    func applyFontSize(_ size: Double) {
        let clamped = Preferences.clampFontSize(size)
        editor.setFontSize(CGFloat(clamped))
        preview.setZoom(Preferences.previewZoom(forFontSize: clamped))
    }

    func applySpellChecking(_ enabled: Bool) {
        editor.setSpellChecking(enabled)
    }

    func applyAutoPair(_ enabled: Bool) {
        editor.setAutoPair(enabled)
    }

    /// Enables/disables scroll sync; re-aligns the preview when turned on.
    func applySyncScrolling(_ enabled: Bool) {
        let wasEnabled = sync.isEnabled
        sync.isEnabled = enabled
        if enabled && !wasEnabled { sync.alignPreviewToEditor() }
    }

    // MARK: View modes

    /// Reading position captured just before a mode change, restored once the panes have re-wrapped.
    private var positionBeforeModeChange: SourcePosition?
    /// Bumped by each mode change; a pending post-animation restore only runs for the latest one.
    private var modeRestoreGeneration = 0
    /// Where the post-animation restore will scroll to. An outline jump during the animation replaces
    /// it, because re-wrapping as the panes resize would otherwise shift the jump's position.
    private var pendingRestore: (position: SourcePosition, fromJump: Bool)?

    func setViewMode(_ mode: ViewMode) {
        guard mode != viewMode else { return }
        positionBeforeModeChange = editor.currentTopPosition()
        viewMode = mode
    }

    /// Runs after a view-mode change has been applied to the split. Changing a pane's width re-wraps
    /// the editor's text while its clip view keeps the same pixel offset, so the top line would drift;
    /// restore the saved source line on the editor first, then align the preview to it.
    func viewModeDidChange(_ mode: ViewMode) {
        if mode != .preview {
            preview.finder.hideBar()   // the preview's own find bar is for Preview-only mode
            editor.focus()
        }
        updateFindMirror(for: mode)
        updateSelectionMirror(for: mode)
        let saved = positionBeforeModeChange ?? editor.currentTopPosition()
        positionBeforeModeChange = nil
        pendingRestore = (saved, false)
        let restore = { [weak self] in
            guard let self, let target = self.pendingRestore else { return }
            self.editor.scroll(to: target.position)
            // An outline jump moves the preview even when sync scrolling is off.
            if target.fromJump { self.preview.scroll(to: target.position) } else { self.sync.alignPreviewToEditor() }
        }
        restore()
        modeRestoreGeneration += 1
        let generation = modeRestoreGeneration
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))   // after the collapse/expand animation
            guard let self, self.modeRestoreGeneration == generation else { return }   // a newer mode change
            restore()
            self.pendingRestore = nil
        }
    }

    // MARK: Selection mirroring

    /// An editor-to-preview update is queued for the end of this turn (coalesces bursts of changes).
    private var selectionPushQueued = false

    /// Split view shows each pane's caret and selection in the other; other modes show nothing mirrored.
    private func updateSelectionMirror(for mode: ViewMode) {
        if mode == .split {
            pushEditorSelectionToPreview()
        } else {
            preview.mirrorSelection(nil)
            editor.hideMirroredCaret()
        }
    }

    /// The editor's selection changed: show it in the preview, unless the change is itself a mirror of
    /// the preview's selection, or the preview has focus (then the user is working there, and any change
    /// here is not theirs). Both checks guard against the panes bouncing a selection back and forth.
    private func editorSelectionChanged() {
        guard viewMode == .split, !editor.isApplyingMirroredSelection, !preview.hasFocus, !selectionPushQueued else { return }
        selectionPushQueued = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.selectionPushQueued = false
                guard self.viewMode == .split, !self.preview.hasFocus else { return }
                self.pushEditorSelectionToPreview()
            }
        }
    }

    private func pushEditorSelectionToPreview() {
        preview.mirrorSelection(SourceSelection(range: editor.selectedRange, in: editor.analysis().lineIndex))
    }

    /// The user selected or clicked in the preview (which has focus): select the same text in the editor.
    private func previewSelectionChanged(_ selection: SourceSelection) {
        guard viewMode == .split else { return }
        editor.showMirroredSelection(selection.range(in: editor.analysis().lineIndex))
    }

    // MARK: Find

    /// Edit ▸ Find. In Preview-only mode the preview's find bar handles it; otherwise the editor's
    /// NSTextFinder does, and in Split its matches are mirrored into the preview (see below).
    func performFind(_ action: NSTextFinder.Action) {
        if viewMode == .preview {
            preview.finder.perform(action)
        } else {
            editor.focus()
            FindAction.send(action)
        }
    }

    /// Split view: the editor's find bar stays the find UI, and whatever it searches for is also
    /// highlighted in the preview (all matches, no "current" one).
    ///
    /// NSTextFinder is not observable, so while in Split a cheap timer (5 Hz, nothing else runs) asks the
    /// editor's scroll view whether its find bar is showing and what is in the bar's search field. The
    /// field is read directly (see `editorFindString`), falling back to the shared find pasteboard.
    /// When the bar closes, the preview's highlights are cleared. Limits: the editor's "Ignore Case"
    /// and search-method (Contains / Full Word / Regex) options are not visible, so the preview always
    /// matches plain text case-insensitively; and highlights lag the editor's bar by up to 0.2 s.
    private func updateFindMirror(for mode: ViewMode) {
        findMirrorTimer?.invalidate()
        findMirrorTimer = nil
        mirroredFindString = nil
        guard mode == .split else {
            preview.finder.clearMirror()
            return
        }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollEditorFind() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        findMirrorTimer = timer
        pollEditorFind()
    }

    private func pollEditorFind() {
        let current = editorFindString()
        guard current != mirroredFindString else { return }
        mirroredFindString = current
        if let current, !current.isEmpty { preview.finder.mirror(current) } else { preview.finder.clearMirror() }
    }

    /// The editor's current search string while its find bar is showing, else nil.
    private func editorFindString() -> String? {
        let scroll = editor.view   // an NSScrollView, which is NSTextFinder's find bar container
        guard scroll.isFindBarVisible else { return nil }
        if let field = scroll.findBarView.flatMap(Self.searchField(in:)) { return field.stringValue }
        return PreviewFinder.findPasteboardString
    }

    private static func searchField(in view: NSView) -> NSSearchField? {
        if let field = view as? NSSearchField { return field }
        for sub in view.subviews { if let found = searchField(in: sub) { return found } }
        return nil
    }

    // MARK: Export

    private var panelWindow: NSWindow? { NSApp.keyWindow ?? editor.view.window }

    func exportHTML() {
        Exporter.exportHTML(markdown: editor.text, preview: preview, documentURL: fileURL, window: panelWindow)
    }

    func exportPDF() {
        Exporter.exportPDF(preview: preview, documentURL: fileURL, window: panelWindow)
    }

    func printDocument() {
        Exporter.print(preview: preview, window: panelWindow)
    }

    // MARK: Copy as Rich Text

    /// Copies the selection (or the whole document) as HTML and RTF, styled like the export.
    func copyAsRichText() {
        let selected = editor.selectedText
        let markdown = selected.isEmpty ? editor.text : selected
        let title = fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
        Task { @MainActor [preview] in
            do {
                let body = try await preview.exportBodyHTML(for: markdown)
                let html = ExportStyles.standalonePage(title: title, bodyHTML: body)
                // The RTF importer has no use for dark-mode or print sheets, and would apply them blindly.
                let sheets = ExportStyles.bundledStylesheets().filter {
                    guard let media = $0.media else { return true }
                    return !media.contains("dark") && !media.contains("print")
                }
                // NSAttributedString(html:) fetches images synchronously on the main thread; leave remote
                // ones out of the RTF so copying never waits on (or contacts) the network.
                let rtfBody = body.replacingOccurrences(
                    of: #"<img\b[^>]*\bsrc\s*=\s*["']?\s*(?:https?:)?//[^>]*>"#, with: "",
                    options: [.regularExpression, .caseInsensitive])
                let rtfHTML = ExportDocument(title: title, bodyHTML: rtfBody, stylesheets: sheets).render()
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(html, forType: .html)
                // NSAttributedString(html:) must run on the main thread; this task is main-actor isolated.
                if let data = rtfHTML.data(using: .utf8),
                   let attributed = NSAttributedString(html: data, options: [
                       .documentType: NSAttributedString.DocumentType.html,
                       .characterEncoding: String.Encoding.utf8.rawValue,
                   ], documentAttributes: nil),
                   let rtf = try? attributed.data(from: NSRange(location: 0, length: attributed.length),
                                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
                    pasteboard.setData(rtf, forType: .rtf)
                }
            } catch {
                NSSound.beep()
                NSLog("Diptych: Copy as Rich Text failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Format

    func insertLink() { editor.insertLink() }
    func setHeading(level: Int) { editor.setHeading(level: level) }
    func tidyTable() { editor.tidyTable() }

    /// Toggles Markdown emphasis markers (`**` or `*`) around the editor selection.
    func toggleEmphasis(marker: String) {
        if marker == "**" { editor.toggleBold() } else { editor.toggleItalic() }
    }
}
