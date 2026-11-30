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

// MARK: - v1.1 contracts (PLAN.md §8.2)

/// How the preview looks. Stored in UserDefaults as JSON under `Preferences.readingSettings`.
public struct ReadingSettings: Equatable, Codable, Sendable {
    /// `auto` ("Style default", v1.4) adds no font rule, so the chosen style's font shows.
    public enum Font: String, CaseIterable, Codable, Sendable { case auto, system, serif, mono }
    /// Maximum width of the text column.
    public enum Width: String, CaseIterable, Codable, Sendable { case narrow, medium, wide, full }
    /// `auto` follows the system appearance; `sepia` is a warm light theme.
    public enum Theme: String, CaseIterable, Codable, Sendable { case auto, light, dark, sepia }

    public var font: Font
    public var width: Width
    public var theme: Theme
    /// The preview style (v1.4, PLAN.md §11.1): `"github"`, `"academic"`, `"book"` or `"user:<file name>"`.
    /// See `StyleID` for parsing.
    public var style: String

    public init(font: Font = .auto, width: Width = .medium, theme: Theme = .auto, style: String = StyleID.github.rawValue) {
        self.font = font
        self.width = width
        self.theme = theme
        self.style = style
    }

    public static let `default` = ReadingSettings()

    private enum CodingKeys: String, CodingKey { case font, width, theme, style }

    /// Tolerant decoding: a missing or unknown value falls back to its default, key by key, so settings
    /// stored by older (or newer) versions keep working.
    ///
    /// Before v1.4 there were no styles and "System" was simply the default font, so JSON without a
    /// `style` key that says `"font": "system"` means "the default look": it becomes `.auto`, which looks
    /// the same with the GitHub style but lets a style chosen later show its own font.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: RawRepresentable>(_ key: CodingKeys, _ fallback: T) -> T where T.RawValue == String {
            guard let raw = try? container.decodeIfPresent(String.self, forKey: key) else { return fallback }
            return T(rawValue: raw) ?? fallback
        }
        let storedStyle = (try? container.decodeIfPresent(String.self, forKey: .style)) ?? nil
        var font: Font = value(.font, Font.auto)
        if storedStyle == nil, font == .system { font = .auto }
        self.init(font: font, width: value(.width, Width.medium), theme: value(.theme, Theme.auto),
                  style: storedStyle ?? StyleID.github.rawValue)
    }
}
