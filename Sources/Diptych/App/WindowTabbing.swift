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
    /// Launch: windows from the last session are restored as they were (separate windows stay
    /// separate), but a file the app was launched to open joins them as a tab. Until restoration
    /// has finished, the two can't be told apart, so windows wait in `waitingForLaunch`.
    private var restorationFinished = false
    private let launchWindows = NSHashTable<NSWindow>.weakObjects()
    private let waitingForLaunch = NSHashTable<NSWindow>.weakObjects()
    private var launchFileURLs: Set<URL> = []

    private var openInTabs: Bool {
        UserDefaults.standard.object(forKey: Preferences.openInTabs) as? Bool ?? Preferences.openInTabsDefault
    }

    private var showTabBar: Bool {
        get { UserDefaults.standard.object(forKey: Preferences.showTabBar) as? Bool ?? Preferences.showTabBarDefault }
        set { UserDefaults.standard.set(newValue, forKey: Preferences.showTabBar) }
    }

    /// Called for every document window once SwiftUI has installed its content.
    ///
    /// AppKit decides whether to tab a window when it is first ordered front, but windows opened
    /// after launch (File ▸ Open, Finder, Open Recent, ⌘N, Quick Open) are already on screen by
    /// now, so they are moved into the frontmost window's tab group here. Windows restored at launch
    /// are left where AppKit restores them.
    func configure(_ window: NSWindow) {
        startObserving()
        guard windows.contains(window) == false else { return }
        // File ▸ Revert To ▸ Browse All Versions shows old versions in windows of their own.
        if Self.isShowingOldVersion(window) {
            window.tabbingMode = .disallowed
            return
        }
        windows.add(window)
        window.tabbingIdentifier = TabbingPolicy.tabbingIdentifier
        window.tabbingMode = Self.appKitMode(openInTabs: openInTabs)
        if !restorationFinished {
            waitingForLaunch.add(window)
        } else if !launchWindows.contains(window) || isLaunchFile(window) {
            placeNewWindow(window)
        }
    }

    /// A window the user just opened: join the frontmost document window, then fix the tab bar.
    private func placeNewWindow(_ window: NSWindow) {
        if window.isVisible { joinFrontmostWindow(window) }
        // Wait until AppKit has placed the window in (or out of) a tab group.
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            self.applyTabBarChoice(to: window, isNewWindow: true)
        }
    }

    private func isLaunchFile(_ window: NSWindow) -> Bool {
        guard let url = (window.windowController?.document as? NSDocument)?.fileURL else { return false }
        return launchFileURLs.contains(Self.normalized(url))
    }

    private static func normalized(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    /// Called once the last session's windows are back. Every window that exists now was either
    /// restored or opened by the launch itself (a Finder double-click on a file).
    private func launchDidFinish() {
        guard !restorationFinished else { return }
        restorationFinished = true
        for window in NSApp.windows { launchWindows.add(window) }
        let waiting = waitingForLaunch.allObjects
        waitingForLaunch.removeAllObjects()
        // One hop later, so the restored windows are on screen to be joined.
        DispatchQueue.main.async {
            for window in waiting where self.isLaunchFile(window) { self.placeNewWindow(window) }
        }
    }

    private static func isShowingOldVersion(_ window: NSWindow) -> Bool {
        let document = window.windowController?.document as? NSDocument
            ?? NSDocumentController.shared.document(for: window)
        return document?.isInViewingMode == true
    }

    /// Window ▸ Show Next Tab / Show Previous Tab. Acts on the frontmost document window, so it also
    /// works while Settings or a panel is key. (AppKit's `selectNextTab` only works on the key window.)
    static func selectTab(next: Bool) {
        let tracked = shared.windows
        let front = [NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 }.first { tracked.contains($0) }
            ?? NSApp.orderedWindows.first { tracked.contains($0) && $0.isVisible }
        guard let window = front, let group = window.tabGroup else { return }
        let tabs = group.windows
        let selected = group.selectedWindow ?? window
        guard let index = tabs.firstIndex(of: selected),
              let target = TabbingPolicy.adjacentTabIndex(from: index, count: tabs.count, forward: next)
        else { return }
        let wasKey = selected.isKeyWindow
        group.selectedWindow = tabs[target]
        if wasKey { tabs[target].makeKeyAndOrderFront(nil) }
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

    /// Called from the app delegate's `applicationWillFinishLaunching`, before any window exists.
    func startObserving() {
        guard observers.isEmpty else { return }
        appliedOpenInTabs = openInTabs
        launchFileURLs = Set(Self.filesInLaunchEvent().map(Self.normalized))
        let center = NotificationCenter.default

        // AppKit posts this once the last session's windows are restored (also when there were
        // none). By then the windows for files the app was launched to open exist too.
        observers.append(center.addObserver(forName: NSApplication.didFinishRestoringWindowsNotification,
                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WindowTabbing.shared.launchDidFinish() }
        })
        // A safety net in case the notice never comes.
        observers.append(center.addObserver(forName: NSApplication.didFinishLaunchingNotification,
                                            object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { WindowTabbing.shared.launchDidFinish() }
        })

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
                // One hop later, so a tab that is closing has left the group.
                DispatchQueue.main.async { [weak window] in
                    guard let window else { return }
                    WindowTabbing.shared.applyTabBarChoice(to: window, isNewWindow: false)
                }
            }
        })

        // A tab closed: the tab left behind may now be alone and need its bar shown or hidden.
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let window, WindowTabbing.shared.windows.contains(window) else { return }
                let others = (window.tabbedWindows ?? []).filter { $0 !== window }
                DispatchQueue.main.async {
                    guard let remaining = others.first(where: { $0.isVisible }) else { return }
                    WindowTabbing.shared.applyTabBarChoice(to: remaining, isNewWindow: false)
                }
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

    /// The files in the Apple event that launched the app (a Finder double-click, `open file.md`).
    /// Only valid during `applicationWillFinishLaunching`.
    private static func filesInLaunchEvent() -> [URL] {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEOpenDocuments),
              let list = event.paramDescriptor(forKeyword: keyDirectObject) else { return [] }
        if list.numberOfItems == 0 { return list.fileURLValue.map { [$0] } ?? [] }
        return (1...list.numberOfItems).compactMap { list.atIndex($0)?.fileURLValue }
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
