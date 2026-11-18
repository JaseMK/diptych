// PHASE 0 STUB — extended by workstream D. Owns the per-window controllers (PLAN.md §2, decision 5).
import SwiftUI
import DiptychCore

@MainActor
final class WindowModel: ObservableObject {
    let editor = EditorController()
    let preview = PreviewController()
    let sync = PaneSync()

    @Published var viewMode: ViewMode = .split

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

    func fileURLChanged(_ url: URL?) { preview.setDocumentURL(url) }
}
