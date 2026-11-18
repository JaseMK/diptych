import Foundation
import DiptychCore

/// Central place for UserDefaults / @AppStorage keys and their defaults.
enum Preferences {
    static let defaultViewMode = "defaultViewMode"      // ViewMode.rawValue
    static let fontSize = "editorFontSize"              // Double, points
    static let syncScrolling = "syncScrolling"          // Bool
    static let spellChecking = "spellChecking"          // Bool

    static let defaultViewModeDefault = ViewMode.split.rawValue
    static let fontSizeDefault: Double = 14
    static let fontSizeRange: ClosedRange<Double> = 11...24
    static let syncScrollingDefault = true
    static let spellCheckingDefault = false

    static func clampFontSize(_ size: Double) -> Double {
        min(max(size, fontSizeRange.lowerBound), fontSizeRange.upperBound)
    }

    /// Preview zoom that tracks the editor font size (14 pt = 100 %).
    static func previewZoom(forFontSize size: Double) -> CGFloat {
        CGFloat(size / fontSizeDefault)
    }
}
