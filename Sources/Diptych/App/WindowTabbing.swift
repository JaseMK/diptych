// Native window tabs (PLAN.md §10.2). Each tab is still its own document window with its own
// WindowModel; this only decides how those windows are grouped and whether the tab bar shows.
import SwiftUI
import AppKit
import DiptychCore

@MainActor
final class WindowTabbing {
    static let shared = WindowTabbing()

    private let windows = NSHashTable<NSWindow>.weakObjects()
    private var observers: [NSObjectProtocol] = []
    private var appliedOpenInTabs: Bool?

    private var openInTabs: Bool {
        UserDefaults.standard.object(forKey: Preferences.openInTabs) as? Bool ?? Preferences.openInTabsDefault
    }

    private var showTabBar: Bool {
        get { UserDefaults.standard.object(forKey: Preferences.showTabBar) as? Bool ?? Preferences.showTabBarDefault }
        set { UserDefaults.standard.set(newValue, forKey: Preferences.showTabBar) }
    }

    /// Called for every document window once SwiftUI has installed its content.
    ///
    /// AppKit decides whether to tab a window when it is first ordered front. Windows restored at
    /// launch get here before that, so setting the mode is enough (and AppKit restores their tab
    /// groups). Windows opened later (File ▸ Open, Finder, Open Recent, ⌘N, Quick Open) are already
    /// on screen by now, so they are moved into the frontmost window's tab group here, before the
    /// screen updates.
    func configure(_ window: NSWindow) {
        startObserving()
        let isNew = !windows.contains(window)
        windows.add(window)
        window.tabbingIdentifier = TabbingPolicy.tabbingIdentifier
        window.tabbingMode = Self.appKitMode(openInTabs: openInTabs)
        if isNew, window.isVisible { joinFrontmostWindow(window) }
        // Wait until AppKit has placed the window in (or out of) a tab group.
        DispatchQueue.main.async { [weak window] in
            guard let window, isNew else { return }
            self.applyTabBarChoice(to: window, isNewWindow: true)
        }
    }

    /// View ▸ Show Next Tab / Show Previous Tab.
    static func selectTab(next: Bool) {
        let front = NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.orderedWindows.first { shared.windows.contains($0) }
        guard let window = front, (window.tabbedWindows?.count ?? 0) > 1 else { return }
        if next { window.selectNextTab(nil) } else { window.selectPreviousTab(nil) }
    }

    private static func appKitMode(openInTabs: Bool) -> NSWindow.TabbingMode {
        switch TabbingPolicy.mode(openInTabs: openInTabs) {
        case .preferred: .preferred
        case .automatic: .automatic
        }
    }

    private func joinFrontmostWindow(_ window: NSWindow) {
        guard (window.tabbedWindows?.count ?? 1) <= 1,
              let host = NSApp.orderedWindows.first(where: { other in
                  other !== window && windows.contains(other) && other.isVisible && !other.isMiniaturized
                      && other.tabbingIdentifier == window.tabbingIdentifier
              }),
              TabbingPolicy.shouldJoinAsTab(mode: TabbingPolicy.mode(openInTabs: openInTabs),
                                            systemPreference: Self.systemPreference,
                                            hostIsFullScreen: host.styleMask.contains(.fullScreen))
        else { return }
        // Add after the host's last tab, as AppKit does, and keep the new tab selected.
        let last = host.tabbedWindows?.last ?? host
        last.addTabbedWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
    }

    private static var systemPreference: TabbingPolicy.SystemPreference {
        switch NSWindow.userTabbingPreference {
        case .always: .always
        case .inFullScreen: .inFullScreen
        case .manual: .manual
        @unknown default: .manual
        }
    }

    /// Shows or hides a lone window's tab bar to match what the user last chose. With tabs off this
    /// runs only for new windows, so View ▸ Show Tab Bar still works on a window afterwards.
    private func applyTabBarChoice(to window: NSWindow, isNewWindow: Bool) {
        guard window.isVisible, let group = window.tabGroup, openInTabs || isNewWindow else { return }
        if TabbingPolicy.shouldToggleTabBar(wanted: TabbingPolicy.wantsTabBar(openInTabs: openInTabs, showTabBar: showTabBar),
                                            tabCount: window.tabbedWindows?.count ?? 1,
                                            isTabBarVisible: group.isTabBarVisible) {
            window.toggleTabBar(nil)
        }
    }

    private func startObserving() {
        guard observers.isEmpty else { return }
        appliedOpenInTabs = openInTabs
        let center = NotificationCenter.default

        // View ▸ Show/Hide Tab Bar is AppKit's own item; remember what the user picked.
        observers.append(center.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: .main) { note in
            let action = (note.userInfo?["MenuItem"] as? NSMenuItem)?.action
            guard action == #selector(NSWindow.toggleTabBar(_:)) else { return }
            MainActor.assumeIsolated { WindowTabbing.shared.tabBarWasToggled() }
        })

        // A tab moved out to its own window (Move Tab to New Window, or dragged out) has no bar of
        // its own yet; give it the user's choice when it comes forward.
        observers.append(center.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let window, WindowTabbing.shared.windows.contains(window) else { return }
                WindowTabbing.shared.applyTabBarChoice(to: window, isNewWindow: false)
            }
        })

        // AppKit adds its own Show Previous/Next Tab items (⌃⇧⇥ / ⌃⇥) to the Window menu when it
        // opens. Commands.swift has items of the same name with ⇧⌘[ / ⇧⌘], so hide AppKit's copies
        // but keep their shortcuts working.
        observers.append(center.addObserver(forName: NSMenu.didAddItemNotification, object: nil, queue: .main) { note in
            // Posted on the main thread (menus are only changed there).
            nonisolated(unsafe) let menu = note.object as? NSMenu
            let index = note.userInfo?["NSMenuItemIndex"] as? Int
            MainActor.assumeIsolated {
                guard let menu, let index, index < menu.items.count else { return }
                WindowTabbing.hideDuplicateTabItem(menu.items[index])
            }
        })

        NSApp.windowsMenu?.items.forEach(Self.hideDuplicateTabItem)   // in case it was already filled

        // Settings ▸ "Open documents in tabs" applies to windows that are already open, too.
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WindowTabbing.shared.settingsMayHaveChanged() }
        })
    }

    private static func hideDuplicateTabItem(_ item: NSMenuItem) {
        guard item.action == #selector(NSWindow.selectNextTab(_:))
                || item.action == #selector(NSWindow.selectPreviousTab(_:)) else { return }
        item.allowsKeyEquivalentWhenHidden = true
        item.isHidden = true
    }

    private func tabBarWasToggled() {
        // Read after AppKit has finished updating the group.
        DispatchQueue.main.async {
            guard let window = NSApp.mainWindow ?? NSApp.keyWindow, self.windows.contains(window),
                  let group = window.tabGroup,
                  let choice = TabbingPolicy.rememberedTabBarChoice(openInTabs: self.openInTabs,
                                                                    tabCount: window.tabbedWindows?.count ?? 1,
                                                                    isTabBarVisible: group.isTabBarVisible)
            else { return }
            if choice != self.showTabBar { self.showTabBar = choice }
        }
    }

    private func settingsMayHaveChanged() {
        let current = openInTabs
        guard current != appliedOpenInTabs else { return }
        appliedOpenInTabs = current
        let mode = Self.appKitMode(openInTabs: current)
        for window in windows.allObjects { window.tabbingMode = mode }
        if current, let window = NSApp.mainWindow, windows.contains(window) {
            applyTabBarChoice(to: window, isNewWindow: false)
        }
    }
}

/// Hands the hosting window to `WindowTabbing`. Attached once per document window in `DiptychApp`.
struct DocumentWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowObservingView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class WindowObservingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { WindowTabbing.shared.configure(window) }
        }
    }
}
