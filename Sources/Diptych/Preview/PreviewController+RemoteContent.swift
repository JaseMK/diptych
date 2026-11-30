import AppKit
import WebKit
import DiptychCore

// Remote content blocking (PLAN.md §11.2).
//
// A compiled WKContentRuleList blocks every http(s) sub-resource of the preview page. It is installed
// on the web view's user content controller before index.html loads, so nothing leaks while it compiles.
// The decision (RemoteContentPolicy.shouldBlock) follows the user's setting, whether the file was
// downloaded (quarantine attribute), and the window's own Load Remote Content choice.
//
// The page counts the remote URLs it references after each render and posts
// {type: "remote-content", count}; when something is blocked, the preview shows RemoteContentBar.

/// The rule list, compiled once per launch and shared by every preview.
@MainActor
enum RemoteContentRuleList {
    private(set) static var compiled: WKContentRuleList?
    private static var finished = false
    private static var compiling = false
    private static var waiters: [(WKContentRuleList?) -> Void] = []

    /// Starts compiling if that has not happened yet.
    static func prepare() {
        guard !finished, !compiling else { return }
        compiling = true
        Task { @MainActor in
            var list: WKContentRuleList?
            do {
                list = try await WKContentRuleListStore.default().compileContentRuleList(
                    forIdentifier: RemoteContentPolicy.ruleListIdentifier,
                    encodedContentRuleList: RemoteContentPolicy.ruleListJSON)
            } catch {
                NSLog("Diptych: could not compile the remote content rule list: \(error.localizedDescription)")
            }
            compiled = list
            finished = true
            compiling = false
            let pending = waiters
            waiters = []
            for waiter in pending { waiter(list) }
        }
    }

    /// Calls `completion` with the list (nil if it failed to compile): right away when it is ready,
    /// otherwise once compiling finishes.
    static func get(_ completion: @escaping (WKContentRuleList?) -> Void) {
        if finished { completion(compiled); return }
        waiters.append(completion)
        prepare()
    }

    static func list() async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in get { continuation.resume(returning: $0) } }
    }
}

/// One preview's blocking state. Owned by `PreviewController.remoteContent`.
@MainActor
final class RemoteContentBlocker {
    private unowned let preview: PreviewController

    /// The user's setting (Settings ▸ Load remote content), followed live.
    private(set) var setting: RemoteContentSetting
    /// The document's URL has been set at least once (until then the file is unknown).
    private var documentKnown = false
    private var isUntitled = true
    private var isQuarantined = false
    /// The user chose Load Remote Content in this window. Not remembered.
    private(set) var allowedForWindow = false
    /// The rule list is (or is about to be) installed and the page is told so.
    private(set) var isBlocking = false
    /// Remote URLs the page reported after its last render.
    private(set) var remoteCount = 0

    /// Called when `hasBlockedContent` changes (for the View menu item).
    var onChange: ((Bool) -> Void)?

    private var installed: WKContentRuleList?
    private var lastReportedBlocked = false
    private var defaultsObserver: NSObjectProtocol?

    init(preview: PreviewController) {
        self.preview = preview
        setting = Self.storedSetting()
        preview.container.remoteBar.onLoad = { [weak self] in self?.loadRemoteContent() }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingMayHaveChanged() }
        }
    }

    isolated deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    /// Something remote was held back in this window: show the bar and enable the menu item.
    var hasBlockedContent: Bool {
        RemoteContentPolicy.hasBlockedContent(isBlocking: isBlocking, remoteCount: remoteCount)
    }

    /// What the policy wants now. Before the document is known, block unless the setting is Always:
    /// the decision is settled (and the rule list removed if need be) before the first render.
    private var wantsBlocking: Bool {
        if !documentKnown { return setting != .always && !allowedForWindow }
        return RemoteContentPolicy.shouldBlock(setting: setting, isQuarantined: isQuarantined,
                                               isUntitled: isUntitled, allowedForWindow: allowedForWindow)
    }

    private static func storedSetting() -> RemoteContentSetting {
        RemoteContentSetting(stored: UserDefaults.standard.string(forKey: Preferences.remoteContent))
    }

    // MARK: Hooks called by PreviewController

    /// Loads `index.html`, after installing the rule list if blocking may apply. Replaces the plain
    /// `webView.load` in `PreviewController.init`.
    func loadPage() {
        RemoteContentRuleList.prepare()
        isBlocking = wantsBlocking
        guard isBlocking else {
            preview.webView.load(URLRequest(url: SchemeURL.indexURL))
            return
        }
        RemoteContentRuleList.get { [weak self] list in
            guard let self else { return }
            if self.isBlocking, let list { self.install(list) }
            self.preview.webView.load(URLRequest(url: SchemeURL.indexURL))
        }
    }

    /// The document's file URL was set or changed (open, Save As, rename): re-check the quarantine
    /// attribute and apply.
    func documentURLDidChange(_ url: URL?) {
        documentKnown = true
        isUntitled = url == nil
        isQuarantined = url.map(RemoteContentPolicy.isQuarantined) ?? false
        apply()
    }

    /// The page (re)loaded: tell it whether images are blocked, before its first render.
    func pageDidBecomeReady() {
        setPageFlag()
    }

    /// The page's `{type: "remote-content", count}` after a render.
    func pageDidReport(count: Int) {
        remoteCount = count
        refreshUI()
    }

    // MARK: Actions

    /// View ▸ Load Remote Content and the bar's button: allow remote content in this window and re-render.
    func loadRemoteContent() {
        guard !allowedForWindow else { return }
        allowedForWindow = true
        apply()
    }

    // MARK: Applying

    private func settingMayHaveChanged() {
        let current = Self.storedSetting()
        guard current != setting else { return }
        setting = current
        apply()
    }

    /// Brings the rule list, the page and the bar in line with the policy, re-rendering on a change.
    private func apply() {
        let block = wantsBlocking
        guard block != isBlocking else {
            refreshUI()
            return
        }
        isBlocking = block
        if block {
            // Compiled when the first preview loaded, so this normally runs at once. The re-render waits
            // for the rule list, so the rebuilt page never requests anything before it is in place.
            RemoteContentRuleList.get { [weak self] list in
                guard let self, self.isBlocking else { return }
                if let list { self.install(list) }
                self.setPageFlag()
                self.rerender()
            }
        } else {
            uninstall()
            setPageFlag()
            rerender()
        }
        refreshUI()
    }

    /// Re-renders the current text with the page's content rebuilt (see `setPageFlag`).
    private func rerender() {
        if preview.isReady, let markdown = preview.currentMarkdown { preview.renderNow(markdown) }
    }

    private func install(_ list: WKContentRuleList) {
        guard installed == nil else { return }
        preview.webView.configuration.userContentController.add(list)
        installed = list
    }

    private func uninstall() {
        guard let list = installed else { return }
        preview.webView.configuration.userContentController.remove(list)
        installed = nil
    }

    /// Marks the page (the next render rebuilds its content so images are requested again).
    private func setPageFlag() {
        guard preview.isReady else { return }   // sent again when the page reports `ready`
        preview.webView.evaluateJavaScript("Diptych.setRemoteContentBlocked(\(isBlocking))", completionHandler: nil)
    }

    private func refreshUI() {
        let blocked = hasBlockedContent
        preview.container.setRemoteBarVisible(blocked)
        guard blocked != lastReportedBlocked else { return }
        lastReportedBlocked = blocked
        onChange?(blocked)
    }
}
