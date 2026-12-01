import Foundation
import DiptychCore

/// Central place for UserDefaults / @AppStorage keys and their defaults.
enum Preferences {
    static let defaultViewMode = "defaultViewMode"      // ViewMode.rawValue
    static let fontSize = "editorFontSize"              // Double, points
    static let syncScrolling = "syncScrolling"          // Bool
    static let spellChecking = "spellChecking"          // Bool
    static let autoPair = "autoPair"                    // Bool
    static let showOutline = "showOutline"              // Bool
    static let showStatusBar = "showStatusBar"          // Bool
    static let outlineWidth = "outlineWidth"            // Double, points (last width the user dragged to)
    static let readingSettings = "readingSettings"      // JSON-encoded ReadingSettings
    static let openInTabs = "openInTabs"                // Bool: new document windows join the frontmost as tabs
    static let showTabBar = "showTabBar"                // Bool: tab bar shown on a window with one tab
    static let offeredSampleStyles = "offeredSampleStyles" // [String]: sample style files already copied into the Styles folder
    static let remoteContent = "remoteContent"          // RemoteContentSetting.rawValue (PLAN.md §11.2)
    static let sidebarTab = "sidebarTab"                // SidebarTab.rawValue: the left panel's tab (PLAN.md §12.1)
    static let recentFolderRoots = "recentFolderRoots"  // [String]: Files roots the user chose, newest first (§12.2)

    static let defaultViewModeDefault = ViewMode.split.rawValue
    static let fontSizeDefault: Double = 14
    static let fontSizeRange: ClosedRange<Double> = 11...24
    static let syncScrollingDefault = true
    static let spellCheckingDefault = false
    static let autoPairDefault = true
    static let showOutlineDefault = false
    static let showStatusBarDefault = true
    static let outlineWidthDefault: Double = 220
    static let outlineWidthRange: ClosedRange<Double> = 140...420
    static let readingSettingsDefault = encodeReadingSettings(.default)
    static let openInTabsDefault = true
    static let showTabBarDefault = true
    static let remoteContentDefault = RemoteContentSetting.default.rawValue
    static let sidebarTabDefault = SidebarTab.outline.rawValue

    /// Decodes the stored JSON; anything unreadable falls back to the defaults.
    static func decodeReadingSettings(_ json: String) -> ReadingSettings {
        guard let data = json.data(using: .utf8),
              let settings = try? JSONDecoder().decode(ReadingSettings.self, from: data) else { return .default }
        return settings
    }

    static func encodeReadingSettings(_ settings: ReadingSettings) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(settings) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func clampFontSize(_ size: Double) -> Double {
        min(max(size, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    static func clampOutlineWidth(_ width: Double) -> CGFloat {
        CGFloat(min(max(width, outlineWidthRange.lowerBound), outlineWidthRange.upperBound))
    }

    /// Preview zoom that tracks the editor font size (14 pt = 100 %).
    static func previewZoom(forFontSize size: Double) -> CGFloat {
        CGFloat(size / fontSizeDefault)
    }
}

/// The left panel's tabs (PLAN.md §12.1).
enum SidebarTab: String {
    case outline, files
}
