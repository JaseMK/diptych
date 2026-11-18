// PHASE 0 STUB — implemented by the lead in Phase 2.
import Foundation
import DiptychCore

@MainActor
final class PaneSync: PaneSyncing {
    weak var editor: EditorScrolling?
    weak var preview: PreviewScrolling?
    /// Source of the editor's current top line, used to re-align after renders.
    var editorTopPosition: () -> SourcePosition = { .top }
    var isEnabled = true

    func editorDidScroll(to position: SourcePosition) {}
    func previewDidScroll(to position: SourcePosition) {}
    func previewDidRender() {}
    /// Align the preview to the editor right now (toggle on, view-mode change).
    func alignPreviewToEditor() {}
}
