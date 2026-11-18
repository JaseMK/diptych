// Owns the per-window controllers (PLAN.md §2, decision 5).
import SwiftUI
import AppKit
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

    /// Called once when the window appears.
    func attach(text: Binding<String>, fileURL: URL?) {
        textBinding = text
        lastKnownText = text.wrappedValue
        self.fileURL = fileURL
        editor.setText(text.wrappedValue)
        preview.setDocumentURL(fileURL)
        preview.renderNow(text.wrappedValue)
    }

    /// Called when the document text changes from outside the editor (revert, external reload).
    func documentTextChanged(_ newText: String) {
        guard newText != lastKnownText else { return }
        lastKnownText = newText
        editor.setText(newText)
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

    func setViewMode(_ mode: ViewMode) {
        guard mode != viewMode else { return }
        viewMode = mode
    }

    /// Runs after a view-mode change has been applied to the split (and its animation has had time to finish).
    func viewModeDidChange(_ mode: ViewMode) {
        if mode != .preview { editor.focus() }
        sync.alignPreviewToEditor()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            self?.sync.alignPreviewToEditor()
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
        guard let tv = editor.view.documentView as? NSTextView else { return }
        let ns = tv.string as NSString
        let sel = tv.selectedRange()
        let m = (marker as NSString).length

        func run(before: Int, after: Int, char: unichar) -> (Int, Int) {
            var nb = 0, na = 0
            var i = before - 1
            while i >= 0, ns.character(at: i) == char { nb += 1; i -= 1 }
            i = after
            while i < ns.length, ns.character(at: i) == char { na += 1; i += 1 }
            return (nb, na)
        }

        let star = (("*" as NSString).character(at: 0))
        let (nb, na) = run(before: sel.location, after: NSMaxRange(sel), char: star)
        let outer = min(nb, na)
        let isBold = marker.count >= 2
        let wrappedOutside = isBold ? outer >= 2 : outer % 2 == 1

        if wrappedOutside {
            // Remove the markers just outside the selection.
            let full = NSRange(location: sel.location - m, length: sel.length + 2 * m)
            let inner = ns.substring(with: sel)
            tv.insertText(inner, replacementRange: full)
            tv.setSelectedRange(NSRange(location: sel.location - m, length: sel.length))
            return
        }

        if sel.length >= 2 * m {
            let selected = ns.substring(with: sel)
            if selected.hasPrefix(marker), selected.hasSuffix(marker) {
                let inner = String(selected.dropFirst(marker.count).dropLast(marker.count))
                tv.insertText(inner, replacementRange: sel)
                tv.setSelectedRange(NSRange(location: sel.location, length: (inner as NSString).length))
                return
            }
        }

        let selected = ns.substring(with: sel)
        tv.insertText(marker + selected + marker, replacementRange: sel)
        tv.setSelectedRange(NSRange(location: sel.location + m, length: sel.length))
    }
}
