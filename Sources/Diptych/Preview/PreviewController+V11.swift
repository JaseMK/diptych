import AppKit
import DiptychCore

// v1.1 preview surface (PLAN.md §8.2).
extension PreviewController {
    /// Applies font, column width and theme to the preview (not to export or print).
    ///
    /// Light and dark are forced through the web view's appearance (WebKit follows it for
    /// `prefers-color-scheme`); sepia is a light appearance plus CSS. The settings are remembered and
    /// re-applied when the page (re)loads, so they survive web-content-process restarts.
    func setReadingSettings(_ settings: ReadingSettings) {
        readingSettings = settings
        webView.appearance = Self.appearance(for: settings.theme)
        applyReadingSettings()
    }

    /// Pushes the remembered settings into the page. Called when the page reports `ready`.
    func applyReadingSettings() {
        guard isReady,
              let data = try? JSONEncoder().encode(readingSettings),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("Diptych.setReadingSettings(\(json))", completionHandler: nil)
    }

    static func appearance(for theme: ReadingSettings.Theme) -> NSAppearance? {
        switch theme {
        case .auto: return nil
        case .light, .sepia: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}
