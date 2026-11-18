// Owns the per-window controllers (PLAN.md §2, decision 5).
import SwiftUI
import AppKit
import QuartzCore
import DiptychCore

@MainActor
final class WindowModel: ObservableObject {
    let editor = EditorController()
    let preview = PreviewController()
    let sync = PaneSync()

    @Published var viewMode: ViewMode = .split

    private(set) var fileURL: URL?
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
        }
    }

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
    func attach(text: Binding<String>, fileURL: URL?) {
        textBinding = text
        DispatchQueue.main.async { [weak self] in self?.observeUndoManager() }   // the window exists by then
        lastKnownText = text.wrappedValue
        self.fileURL = fileURL
        editor.setText(text.wrappedValue)
        preview.setDocumentURL(fileURL)
        preview.renderNow(text.wrappedValue)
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
    }

    func fileURLChanged(_ url: URL?) {
        fileURL = url
        preview.setDocumentURL(url)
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

    /// Enables/disables scroll sync; re-aligns the preview when turned on.
    func applySyncScrolling(_ enabled: Bool) {
        let wasEnabled = sync.isEnabled
        sync.isEnabled = enabled
        if enabled && !wasEnabled { sync.alignPreviewToEditor() }
    }

    // MARK: View modes

    /// Reading position captured just before a mode change, restored once the panes have re-wrapped.
    private var positionBeforeModeChange: SourcePosition?

    func setViewMode(_ mode: ViewMode) {
        guard mode != viewMode else { return }
        positionBeforeModeChange = editor.currentTopPosition()
        viewMode = mode
    }

    /// Runs after a view-mode change has been applied to the split. Changing a pane's width re-wraps
    /// the editor's text while its clip view keeps the same pixel offset, so the top line would drift;
    /// restore the saved source line on the editor first, then align the preview to it.
    func viewModeDidChange(_ mode: ViewMode) {
        if mode != .preview { editor.focus() }
        let saved = positionBeforeModeChange ?? editor.currentTopPosition()
        positionBeforeModeChange = nil
        let restore = { [weak self] in
            guard let self else { return }
            self.editor.scroll(to: saved)
            self.sync.alignPreviewToEditor()
        }
        restore()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))   // after the collapse/expand animation
            restore()
        }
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

    // MARK: Format

    /// Toggles Markdown emphasis markers (`**` or `*`) around the editor selection.
    func toggleEmphasis(marker: String) {
        if marker == "**" { editor.toggleBold() } else { editor.toggleItalic() }
    }
}
