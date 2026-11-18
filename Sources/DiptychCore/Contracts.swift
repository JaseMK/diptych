// Contracts shared by every Diptych workstream. See PLAN.md §3.
// FROZEN after Phase 0: changes need the lead's sign-off, recorded in PLAN.md.

import Foundation

/// The three window layouts.
public enum ViewMode: String, CaseIterable, Codable, Sendable {
    case editor, split, preview
}

/// A position in the source text. `line` is 0-based and fractional:
/// 12.5 means "halfway through line 12".
public struct SourcePosition: Equatable, Codable, Sendable {
    public var line: Double
    public init(line: Double) { self.line = max(0, line) }
    public static let top = SourcePosition(line: 0)
}

@MainActor public protocol EditorScrolling: AnyObject {
    /// Scroll so `position` sits at the top of the visible area. Must not echo a scroll event back.
    func scroll(to position: SourcePosition)
}

@MainActor public protocol PreviewScrolling: AnyObject {
    /// Scroll so `position` sits at the top of the visible area. Must not echo a scroll event back.
    func scroll(to position: SourcePosition)
}

@MainActor public protocol PaneSyncing: AnyObject {
    /// User-driven editor scrolls only.
    func editorDidScroll(to position: SourcePosition)
    /// User-driven preview scrolls only.
    func previewDidScroll(to position: SourcePosition)
    /// Called after each completed preview render, so the preview can be re-aligned.
    func previewDidRender()
}

/// Messages posted from preview.js, decoded by the preview host.
public enum PreviewMessage: Equatable, Sendable {
    case ready
    case rendered
    case scroll(SourcePosition)

    /// Decodes the body of `window.webkit.messageHandlers.diptych.postMessage(...)`.
    public init?(body: Any) {
        guard let dict = body as? [String: Any], let type = dict["type"] as? String else { return nil }
        switch type {
        case "ready": self = .ready
        case "rendered": self = .rendered
        case "scroll":
            guard let line = (dict["line"] as? NSNumber)?.doubleValue else { return nil }
            self = .scroll(SourcePosition(line: line))
        default: return nil
        }
    }
}
