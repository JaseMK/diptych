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
    /// Told about every user-driven scroll in either pane (before the echo guards), so the outline can
    /// follow the reading position even while scroll sync is off.
    var onPositionChange: ((SourcePosition) -> Void)?
    /// Called after every completed preview render.
    var onPreviewRender: (() -> Void)?

    /// How long to ignore a pane's scroll events after PaneSync moved it.
    private let echoWindow: CFTimeInterval = 0.15
    private var ignoreEditorUntil: CFTimeInterval = 0
    private var ignorePreviewUntil: CFTimeInterval = 0

    private var now: CFTimeInterval { CACurrentMediaTime() }

    func editorDidScroll(to position: SourcePosition) {
        if now >= ignoreEditorUntil { onPositionChange?(position) }
        guard isEnabled, now >= ignoreEditorUntil else { return }
        drivePreview(to: position)
    }

    func previewDidScroll(to position: SourcePosition) {
        if now >= ignorePreviewUntil { onPositionChange?(position) }
        guard isEnabled, now >= ignorePreviewUntil else { return }
        ignoreEditorUntil = now + echoWindow
        editor?.scroll(to: position)
    }

    func previewDidRender() {
        onPreviewRender?()
        // The editor is the source of truth while typing; keep the preview on the same line.
        guard isEnabled else { return }
        drivePreview(to: editorTopPosition())
    }

    /// Align the preview to the editor right now (sync toggled on, view-mode change).
    func alignPreviewToEditor() {
        guard isEnabled else { return }
        drivePreview(to: editorTopPosition())
    }

    /// Jumps both panes to `position` (outline clicks), whether or not scroll sync is on and in every view
    /// mode. `moveEditor` performs the editor side (e.g. `goToLine`); both panes' scroll events are then
    /// ignored briefly so neither pane drags the other back.
    func jump(to position: SourcePosition, moveEditor: () -> Void) {
        ignoreEditorUntil = now + 2 * echoWindow
        ignorePreviewUntil = now + 2 * echoWindow
        moveEditor()
        preview?.scroll(to: position)
        onPositionChange?(position)
    }

    private func drivePreview(to position: SourcePosition) {
        ignorePreviewUntil = now + echoWindow
        preview?.scroll(to: position)
    }
}
