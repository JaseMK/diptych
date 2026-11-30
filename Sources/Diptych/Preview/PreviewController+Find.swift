import AppKit
import WebKit

// Find in the preview (PLAN.md §10.3).
//
// Matching, highlighting and scrolling all happen in the page (`Diptych.find`, `findStep`, `clearFind`
// in preview.js, drawn with the CSS Custom Highlight API: nothing is added to the DOM, and printing
// suspends it). This file is the native side:
//  - `PreviewContainerView` hosts the web view with an optional find bar above it;
//  - `PreviewFinder` drives the bar and the page, in one of two modes:
//      .bar     Preview-only: the user searches with the bar below (⌘F), all matches are highlighted
//               and one is current;
//      .mirror  Split: the editor's own NSTextFinder bar is the UI, and its search string is pushed
//               here so the same text is highlighted in the preview (all matches, no current one).
//    WindowModel decides which applies and, in Split, watches the editor's find bar.

/// One search result as reported by the page. `index` is the 0-based current match, -1 for none.
struct FindStatus: Equatable {
    var index: Int
    var count: Int
    var capped: Bool

    init(index: Int, count: Int, capped: Bool) {
        self.index = index
        self.count = count
        self.capped = capped
    }

    init?(_ value: Any?) {
        guard let dict = value as? [String: Any],
              let index = (dict["index"] as? NSNumber)?.intValue,
              let count = (dict["count"] as? NSNumber)?.intValue else { return nil }
        self.init(index: index, count: count, capped: (dict["capped"] as? NSNumber)?.boolValue ?? false)
    }
}

/// Holds the web view and, when shown, the find bar and the remote content bar above it (find bar
/// first, remote content bar under it; PLAN.md §11.2). The web view fills everything below the bars;
/// with both hidden it fills the view (and keeps its automatic toolbar inset).
@MainActor
final class PreviewContainerView: NSView {
    let webView: WKWebView
    let findBar = PreviewFindBar()
    let remoteBar = RemoteContentBar()
    private(set) var isFindBarVisible = false
    private(set) var isRemoteBarVisible = false

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        addSubview(webView)
        addSubview(findBar)
        addSubview(remoteBar)
        findBar.isHidden = true
        remoteBar.isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setFindBarVisible(_ visible: Bool) {
        guard visible != isFindBarVisible else { return }
        isFindBarVisible = visible
        findBar.isHidden = !visible
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    func setRemoteBarVisible(_ visible: Bool) {
        guard visible != isRemoteBarVisible else { return }
        isRemoteBarVisible = visible
        remoteBar.isHidden = !visible
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard isFindBarVisible || isRemoteBarVisible else {
            webView.frame = bounds
            return
        }
        // Below the toolbar (the safe area), which this view extends under.
        var top = min(safeAreaRect.maxY, bounds.maxY)
        if isFindBarVisible {
            let barHeight = PreviewFindBar.height
            findBar.frame = NSRect(x: 0, y: top - barHeight, width: bounds.width, height: barHeight)
            top -= barHeight
        }
        if isRemoteBarVisible {
            let barHeight = RemoteContentBar.height
            remoteBar.frame = NSRect(x: 0, y: top - barHeight, width: bounds.width, height: barHeight)
            top -= barHeight
        }
        webView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, top))
    }
}

/// Drives the find bar and the page's find. Created lazily by `PreviewController.finder`.
@MainActor
final class PreviewFinder {
    private enum Mode { case none, bar, mirror }

    private unowned let preview: PreviewController
    private var mode = Mode.none
    /// Bumped by every search; a slow answer for an older search is ignored.
    private var generation = 0
    private var lastBarQuery = ""
    private var lastBarCase = false
    private var mirrorQuery = ""

    private var bar: PreviewFindBar { preview.container.findBar }
    var isBarVisible: Bool { preview.container.isFindBarVisible }

    init(preview: PreviewController) {
        self.preview = preview
        bar.onQueryChange = { [weak self] in self?.barQueryChanged() }
        bar.onStep = { [weak self] forward in self?.step(forward: forward) }
        bar.onClose = { [weak self] in self?.hideBar() }
    }

    // MARK: Preview-only mode: the bar

    /// Menu actions for Preview-only mode (Edit ▸ Find). Replace is editor-only.
    func perform(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface:
            showBar()
        case .nextMatch, .previousMatch:
            // First use opens the bar and lands on the first match instead of skipping it.
            if isBarVisible { step(forward: action == .nextMatch) } else { showBar() }
        case .setSearchString:
            useSelectionForFind()
        default:
            break
        }
    }

    func showBar() {
        mode = .bar
        preview.container.setFindBarVisible(true)
        // Like every Mac find bar, start from the shared find pasteboard (also what the editor's bar uses).
        if let shared = Self.findPasteboardString, !shared.isEmpty { bar.searchString = shared }
        bar.focusField()
        search(force: true)
    }

    func hideBar() {
        guard isBarVisible else { return }
        preview.container.setFindBarVisible(false)
        mode = .none
        generation += 1
        preview.clearFindHighlights()
        preview.webView.window?.makeFirstResponder(preview.webView)
    }

    private func barQueryChanged() {
        Self.setFindPasteboardString(bar.searchString)
        search(force: false)
    }

    private func search(force: Bool) {
        let query = bar.searchString
        let caseSensitive = bar.caseSensitive
        guard force || query != lastBarQuery || caseSensitive != lastBarCase else { return }
        lastBarQuery = query
        lastBarCase = caseSensitive
        guard !Self.normalised(query).isEmpty else {
            generation += 1
            preview.clearFindHighlights()
            bar.showStatus(index: -1, count: 0, capped: false, hasQuery: false)
            return
        }
        guard preview.isReady else { return }   // `pageDidBecomeReady` searches again
        generation += 1
        let mine = generation
        preview.findInPage(query, caseSensitive: caseSensitive, highlightOnly: false) { [weak self] status in
            guard let self, let status, mine == generation, mode == .bar else { return }
            bar.showStatus(index: status.index, count: status.count, capped: status.capped, hasQuery: true)
        }
    }

    private func step(forward: Bool) {
        guard mode == .bar, preview.isReady, !Self.normalised(bar.searchString).isEmpty else { return }
        generation += 1
        let mine = generation
        preview.stepFind(forward: forward) { [weak self] status in
            guard let self, let status, mine == generation, mode == .bar else { return }
            bar.showStatus(index: status.index, count: status.count, capped: status.capped, hasQuery: true)
        }
    }

    /// ⌘E: the page's selection becomes the search string.
    private func useSelectionForFind() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let selection = await preview.selectedText()
                .components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !selection.isEmpty else { return }
            Self.setFindPasteboardString(selection)
            if isBarVisible {
                bar.searchString = selection
                search(force: false)
            }
        }
    }

    // MARK: Split mode: mirroring the editor's find bar

    /// Highlights `query` everywhere in the preview, with no current match (the editor's find bar owns that).
    func mirror(_ query: String) {
        guard !isBarVisible else { return }
        guard !Self.normalised(query).isEmpty else { clearMirror(); return }
        mode = .mirror
        mirrorQuery = query
        guard preview.isReady else { return }
        generation += 1
        preview.findInPage(query, caseSensitive: false, highlightOnly: true) { _ in }
    }

    /// The editor's find bar closed (or the mode changed): remove the mirrored highlights.
    func clearMirror() {
        guard mode == .mirror else { return }
        mode = .none
        mirrorQuery = ""
        generation += 1
        preview.clearFindHighlights()
    }

    // MARK: Page events

    /// The page (re)loaded, e.g. after its web process was restarted: the highlights are gone, search again.
    func pageDidBecomeReady() {
        switch mode {
        case .bar: search(force: true)
        case .mirror: mirror(mirrorQuery)
        case .none: break
        }
    }

    /// The page re-rendered under an active search and reports the new match count.
    func pageDidReport(_ status: FindStatus) {
        guard mode == .bar else { return }
        bar.showStatus(index: status.index, count: status.count, capped: status.capped, hasQuery: true)
    }

    // MARK: Find pasteboard

    private static var findPasteboard: NSPasteboard { NSPasteboard(name: .find) }

    static var findPasteboardString: String? {
        findPasteboard.string(forType: .string)?.replacingOccurrences(of: "\n", with: " ")
    }

    private static func setFindPasteboardString(_ string: String) {
        guard !string.isEmpty else { return }
        findPasteboard.clearContents()
        findPasteboard.setString(string, forType: .string)
    }

    /// Whitespace-only queries search for nothing, as in the page.
    private static func normalised(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Page bridge

extension PreviewController {
    // The page's calls are dispatched synchronously (not from a Task), so they reach the page in the order
    // they were made: a clear issued right after a search cannot overtake it.

    func findInPage(_ query: String, caseSensitive: Bool, highlightOnly: Bool,
                    completion: @escaping @MainActor (FindStatus?) -> Void) {
        guard isReady else { completion(nil); return }
        let options: [String: Any] = ["caseSensitive": caseSensitive, "highlightOnly": highlightOnly]
        webView.callAsyncJavaScript(
            "return Diptych.find(query, options)", arguments: ["query": query, "options": options],
            in: nil, in: .page) { result in
            let status = FindStatus((try? result.get()) as Any?)
            MainActor.assumeIsolated { completion(status) }
        }
    }

    func stepFind(forward: Bool, completion: @escaping @MainActor (FindStatus?) -> Void) {
        guard isReady else { completion(nil); return }
        webView.callAsyncJavaScript(
            "return Diptych.findStep(direction)", arguments: ["direction": forward ? 1 : -1],
            in: nil, in: .page) { result in
            let status = FindStatus((try? result.get()) as Any?)
            MainActor.assumeIsolated { completion(status) }
        }
    }

    func clearFindHighlights() {
        guard isReady else { return }
        webView.evaluateJavaScript("Diptych.clearFind()", completionHandler: nil)
    }

    func selectedText() async -> String {
        guard isReady else { return "" }
        let result = try? await webView.callAsyncJavaScript(
            "return Diptych.selectedText()", arguments: [:], in: nil, contentWorld: .page)
        return result as? String ?? ""
    }
}
