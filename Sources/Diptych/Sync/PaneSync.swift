import Foundation
import QuartzCore
import DiptychCore

/// Keeps the editor and preview scrolled to the same place in the source.
///
/// Each pane reports *user-driven* scrolls only (both sides flag their own programmatic scrolls).
/// As a second guard against ping-pong — e.g. trackpad momentum events arriving after the other
/// pane has started to drive — events from a pane are ignored for a short window after PaneSync
/// has moved that pane programmatically.
@MainActor
final class PaneSync: PaneSyncing {
    weak var editor: EditorScrolling?
    weak var preview: PreviewScrolling?
    /// Source of the editor's current top line, used to re-align after renders.
    var editorTopPosition: () -> SourcePosition = { .top }
    var isEnabled = true

    /// How long to ignore a pane's scroll events after PaneSync moved it.
    private let echoWindow: CFTimeInterval = 0.15
    private var ignoreEditorUntil: CFTimeInterval = 0
    private var ignorePreviewUntil: CFTimeInterval = 0

    private var now: CFTimeInterval { CACurrentMediaTime() }

    func editorDidScroll(to position: SourcePosition) {
        guard isEnabled, now >= ignoreEditorUntil else { return }
        drivePreview(to: position)
    }

    func previewDidScroll(to position: SourcePosition) {
        guard isEnabled, now >= ignorePreviewUntil else { return }
        ignoreEditorUntil = now + echoWindow
        editor?.scroll(to: position)
    }

    func previewDidRender() {
        // The editor is the source of truth while typing; keep the preview on the same line.
        guard isEnabled else { return }
        drivePreview(to: editorTopPosition())
    }

    /// Align the preview to the editor right now (sync toggled on, view-mode change).
    func alignPreviewToEditor() {
        guard isEnabled else { return }
        drivePreview(to: editorTopPosition())
    }

    private func drivePreview(to position: SourcePosition) {
        ignorePreviewUntil = now + echoWindow
        preview?.scroll(to: position)
    }
}
