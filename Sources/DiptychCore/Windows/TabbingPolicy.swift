import Foundation

/// Decisions about native window tabs (PLAN.md §10.2), kept free of AppKit so they can be tested.
/// The app maps `Mode` to `NSWindow.TabbingMode` and applies the tab-bar decisions to each window.
public enum TabbingPolicy {
    /// How a document window joins other windows.
    public enum Mode: Equatable, Sendable {
        /// Always open as a tab of the frontmost document window.
        case preferred
        /// Follow System Settings ▸ Desktop & Dock ▸ "Prefer tabs when opening documents".
        case automatic
    }

    /// The identifier every document window shares, so any of them can be tabbed together.
    public static let tabbingIdentifier = "com.diptych.document"

    public static func mode(openInTabs: Bool) -> Mode {
        openInTabs ? .preferred : .automatic
    }

    /// The tab to select for Show Next Tab / Show Previous Tab, wrapping around at either end, or
    /// nil when there is no other tab.
    public static func adjacentTabIndex(from index: Int, count: Int, forward: Bool) -> Int? {
        guard count > 1, (0..<count).contains(index) else { return nil }
        return (index + (forward ? 1 : count - 1)) % count
    }

    /// System Settings ▸ Desktop & Dock ▸ "Prefer tabs when opening documents".
    public enum SystemPreference: Equatable, Sendable {
        case always, inFullScreen, manual
    }

    /// Whether a document window that is already on screen should join the frontmost document
    /// window as a tab. SwiftUI hands the window over only after it is shown, which is too late for
    /// AppKit's own tabbing, so the app adds the tab itself, following the same rules AppKit would.
    public static func shouldJoinAsTab(mode: Mode, systemPreference: SystemPreference,
                                       hostIsFullScreen: Bool) -> Bool {
        switch mode {
        case .preferred: true
        case .automatic:
            switch systemPreference {
            case .always: true
            case .inFullScreen: hostIsFullScreen
            case .manual: false
            }
        }
    }

    /// Whether a window that is alone in its tab group should show the tab bar. With "Open
    /// documents in tabs" on, that is the user's last choice (shown by default, so people can see
    /// tabs exist). With it off, new windows open without one, as separate windows normally do.
    public static func wantsTabBar(openInTabs: Bool, showTabBar: Bool) -> Bool {
        openInTabs && showTabBar
    }

    /// Whether a window's tab bar should be toggled so it matches `wanted`. Only a window that is
    /// alone in its tab group is changed: with two or more tabs AppKit always shows the bar (and
    /// disables View ▸ Hide Tab Bar).
    public static func shouldToggleTabBar(wanted: Bool, tabCount: Int, isTabBarVisible: Bool) -> Bool {
        tabCount <= 1 && isTabBarVisible != wanted
    }

    /// The choice to remember after the user used View ▸ Show/Hide Tab Bar, or nil when there is
    /// nothing to remember: the window has several tabs (so the bar's visibility was not a choice),
    /// or tabs are off (the choice then applies to that window only).
    public static func rememberedTabBarChoice(openInTabs: Bool, tabCount: Int, isTabBarVisible: Bool) -> Bool? {
        openInTabs && tabCount <= 1 ? isTabBarVisible : nil
    }
}
