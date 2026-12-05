import AppKit
import WebKit
import DiptychCore

/// Hosts the preview web view: loads `diptych://app/index.html`, feeds it Markdown, bridges its messages
/// and enforces the link policy (PLAN.md §3.4).
@MainActor
final class PreviewController: NSObject, PreviewScrolling, WKNavigationDelegate, WKUIDelegate {
    /// Set by WindowModel.
    weak var sync: PaneSyncing?

    let webView: WKWebView
    /// Holds the web view and the find bar (PreviewController+Find.swift).
    let container: PreviewContainerView
    /// The view to place in the split.
    var view: NSView { container }
    /// Find in the preview: the find bar in Preview-only mode, and the mirror of the editor's search in Split.
    private(set) lazy var finder = PreviewFinder(preview: self)
    /// Remote content blocking (PreviewController+RemoteContent.swift, PLAN.md §11.2).
    private(set) lazy var remoteContent = RemoteContentBlocker(preview: self)

    /// File URL of the open document (nil when untitled).
    private(set) var documentURL: URL?
    /// The most recent Markdown handed to `render`/`renderNow` (used for export and print).
    private(set) var currentMarkdown: String?
    /// The slide size when the document is a Marp deck (issue #4), as the page reported after its last
    /// render; nil otherwise. PDF export and print use it as the paper size.
    private(set) var slideSize: SlideSize?

    private let schemeHandler: DiptychSchemeHandler
    private let messageProxy: WeakScriptMessageHandler

    private(set) var isReady = false
    private var hasRendered = false
    /// Reading settings (font, width, theme); re-applied whenever the page reports `ready`.
    var readingSettings = ReadingSettings.default
    private var readyWaiters: [CheckedContinuation<Void, Never>] = []
    private var debounceTask: Task<Void, Never>?
    /// A debounced render is waiting to run.
    private var renderPending = false

    /// Split view: the editor's selection shown in the page (nil: none). Sent with the next render while
    /// one is pending, so the page never maps it onto text it does not have yet.
    private(set) var mirroredSelection: SourceSelection?
    /// Split view: told about the user's own selection in the page, only while the preview has focus.
    var onSelectionReport: ((SourceSelection) -> Void)?

    /// Debounce between the last keystroke and the render.
    static let renderDelay: Duration = .milliseconds(120)

    override init() {
        schemeHandler = DiptychSchemeHandler()
        messageProxy = WeakScriptMessageHandler()

        let config = Self.makeConfiguration(schemeHandler: schemeHandler)
        config.userContentController.add(messageProxy, name: Self.messageHandlerName)
        #if DEBUG
        // Debug builds forward page errors and console output to the Xcode/`log` console.
        let forwarder = """
        (function () {
          function send(t) { try { window.webkit.messageHandlers.diptych.postMessage({type: "debug-log", text: String(t)}); } catch (e) {} }
          window.addEventListener("error", function (e) { send("error: " + e.message + " @" + e.filename + ":" + e.lineno); });
          window.addEventListener("unhandledrejection", function (e) { send("unhandled rejection: " + e.reason); });
          window.addEventListener("securitypolicyviolation", function (e) { send("CSP violation: " + e.violatedDirective + " " + e.blockedURI); });
          ["error", "warn"].forEach(function (k) { var o = console[k]; console[k] = function () { send("console." + k + ": " + Array.from(arguments).join(" ")); o.apply(console, arguments); }; });
        })();
        """
        config.userContentController.addUserScript(WKUserScript(source: forwarder, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        #endif

        let web = PreviewWebView(frame: .zero, configuration: config)
        webView = web
        container = PreviewContainerView(webView: web)
        super.init()

        messageProxy.handler = { [weak self] body in self?.handle(messageBody: body) }
        StyleLibrary.shared.register(self)   // reloads the user style here when its file is saved
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsMagnification = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        Self.setDrawsBackground(false, on: webView)   // no white flash in dark mode before the first render
        remoteContent.loadPage()   // loads index.html once the remote content rule list is in place
    }

    isolated deinit {
        debounceTask?.cancel()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.messageHandlerName)
        for waiter in readyWaiters { waiter.resume() }
    }

    // MARK: - Public surface (PLAN.md §3.5)

    /// The document's file URL (nil when untitled). The folder is derived here and used to resolve
    /// relative images and links; re-renders if it changed so images that failed to load are retried.
    func setDocumentURL(_ url: URL?) {
        documentURL = url
        remoteContent.documentURLDidChange(url)   // a new file may or may not be a downloaded one
        let folder = url?.deletingLastPathComponent()
        guard folder?.standardizedFileURL.path != schemeHandler.documentFolder?.standardizedFileURL.path else { return }
        schemeHandler.documentFolder = folder
        if hasRendered, let markdown = currentMarkdown { dispatchRender(markdown) }
    }

    /// Debounced render, for typing.
    func render(_ markdown: String) {
        currentMarkdown = markdown
        guard isReady else { return }   // delivered when `ready` arrives
        debounceTask?.cancel()
        renderPending = true
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: Self.renderDelay)
            guard !Task.isCancelled, let self else { return }
            self.dispatchRender(markdown)
        }
    }

    /// Immediate render, for first load and revert.
    func renderNow(_ markdown: String) {
        currentMarkdown = markdown
        debounceTask?.cancel()
        debounceTask = nil
        guard isReady else { return }
        dispatchRender(markdown)
    }

    /// Zoom the rendered text (1.0 = actual size).
    func setZoom(_ scale: CGFloat) { webView.pageZoom = scale }

    /// Split view: show the editor's selection or caret in the page (nil clears it). Drawn over the page:
    /// it never scrolls the preview, takes focus or changes the page's own selection reports.
    func mirrorSelection(_ selection: SourceSelection?) {
        guard selection != mirroredSelection else { return }
        mirroredSelection = selection
        guard isReady, !renderPending else { return }   // goes out with the render (see dispatchRender)
        webView.callAsyncJavaScript("Diptych.mirrorSelection(sel)", arguments: ["sel": selection?.scriptArgument ?? NSNull()],
                                    in: nil, in: .page) { _ in }
    }

    /// The preview (the web view or anything inside it) is the window's first responder.
    var hasFocus: Bool {
        guard let responder = webView.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: webView)
    }

    func scroll(to position: SourcePosition) {
        guard isReady else { return }
        run("Diptych.scrollToLine(\(JSLiteral.number(position.line)))")
    }

    /// Body HTML for export: sanitised, highlighted, original URLs (Diptych.renderForExport). Self-contained:
    /// Mermaid diagrams are inline SVG and maths is MathML. The page function may return a Promise (diagrams
    /// render asynchronously); `callAsyncJavaScript` awaits it.
    func exportBodyHTML(for markdown: String) async throws -> String {
        guard await waitUntilReady(timeout: .seconds(10)) else { throw CocoaError(.featureUnsupported) }
        // Arguments are passed natively (no JS literal to build and parse): much cheaper for big documents.
        let result = try await webView.callAsyncJavaScript(
            "return Diptych.renderForExport(md)", arguments: ["md": markdown], contentWorld: .page)
        return result as? String ?? ""
    }

    /// Marp decks (issue #4): the sanitised slides and Marp's CSS for a standalone deck, or nil when the
    /// Markdown is not a deck (Diptych.slideDeckForExport). The page loads Marp first if it has to.
    func exportSlideDeck(for markdown: String) async throws -> (html: String, css: String)? {
        guard await waitUntilReady(timeout: .seconds(10)) else { throw CocoaError(.featureUnsupported) }
        let result = try await webView.callAsyncJavaScript(
            "return await Diptych.slideDeckForExport(md)", arguments: ["md": markdown], contentWorld: .page)
        guard let dict = result as? [String: Any], let html = dict["html"] as? String, let css = dict["css"] as? String
        else { return nil }
        return (html, css)
    }

    // MARK: - Rendering

    private func dispatchRender(_ markdown: String) {
        renderPending = false
        // callAsyncJavaScript passes the text as a native argument; building a JS string literal for a
        // 1 MB document cost ~35 ms of main-thread time per render.
        // The mirrored selection rides along in the same call, so the page paints it on the new text in
        // the same turn as the render (no flash of a caret mapped onto the old text).
        // While the preview has focus the user is working there: send no mirror (painting one would drop
        // a selection they may have just made, before the page has reported it).
        if hasFocus { mirroredSelection = nil }
        let selection: Any = mirroredSelection?.scriptArgument ?? NSNull()
        webView.callAsyncJavaScript("Diptych.render(md); Diptych.mirrorSelection(sel)",
                                    arguments: ["md": markdown, "sel": selection], in: nil, in: .page) { result in
            #if DEBUG
            if case .failure(let error) = result { NSLog("Diptych preview render error: \(error.localizedDescription)") }
            #endif
        }
    }

    private func run(_ script: String) {
        webView.evaluateJavaScript(script) { _, error in
            #if DEBUG
            if let error { NSLog("Diptych preview JS error: \(error.localizedDescription)") }
            #endif
        }
    }

    /// Waits for the page's `ready`; false on timeout (e.g. the renderer failed to load).
    private func waitUntilReady(timeout: Duration) async -> Bool {
        if isReady { return true }
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            let waiters = self.readyWaiters
            self.readyWaiters = []
            for waiter in waiters { waiter.resume() }
        }
        await withCheckedContinuation { readyWaiters.append($0) }
        timeoutTask.cancel()
        return isReady
    }

    /// Encodes a Swift string as a safe JavaScript string literal.
    static func jsString(_ text: String) -> String { JSLiteral.string(text) }

    // MARK: - Messages from preview.js

    static let messageHandlerName = "diptych"

    fileprivate func handle(messageBody body: Any) {
        #if DEBUG
        if let dict = body as? [String: Any], dict["type"] as? String == "debug-log" {
            NSLog("Diptych preview page: \(dict["text"] ?? "")")
            return
        }
        #endif
        // Find results the page reports on its own after a re-render (not part of the frozen contract).
        if let dict = body as? [String: Any], dict["type"] as? String == "find-status" {
            if let status = FindStatus(dict) { finder.pageDidReport(status) }
            return
        }
        // Selection mirroring (not part of the frozen contract either). Only a selection the user makes
        // here counts: while another pane has focus, a change in the page is never the user's.
        if let dict = body as? [String: Any], dict["type"] as? String == "selection" {
            mirroredSelection = nil   // the page drops the editor's mirror whenever it reports its own selection
            if hasFocus, let selection = SourceSelection(message: dict) { onSelectionReport?(selection) }
            return
        }
        // The slide size after a render: a Marp deck, or not (issue #4).
        if let message = SlideSizeMessage(body: body) {
            slideSize = message.size
            return
        }
        // Remote content the page found after a render (PLAN.md §11.2).
        if let count = RemoteContentPolicy.remoteCount(fromMessage: body) {
            remoteContent.pageDidReport(count: count)
            return
        }
        guard let message = PreviewMessage(body: body) else { return }
        switch message {
        case .ready:
            isReady = true
            applyReadingSettings()
            remoteContent.pageDidBecomeReady()   // before the render below
            if let markdown = currentMarkdown { dispatchRender(markdown) }
            finder.pageDidBecomeReady()   // after the render: a restarted page loses its highlights
            let waiters = readyWaiters
            readyWaiters = []
            for waiter in waiters { waiter.resume() }
        case .rendered:
            if !hasRendered {
                hasRendered = true
                Self.setDrawsBackground(true, on: webView)   // the page paints its own (dark-aware) background now
            }
            sync?.previewDidRender()
        case .scroll(let position):
            sync?.previewDidScroll(to: position)
        }
    }

    // MARK: - Navigation policy (PLAN.md §3.4)

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        let isLink = navigationAction.navigationType == .linkActivated
        let action = LinkPolicy.classify(navigationAction.request.url, isLinkActivation: isLink,
                                         documentFolder: schemeHandler.documentFolder)
        switch action {
        case .allow:
            return .allow
        case .openExternally(let url):
            NSWorkspace.shared.open(url)
        case .scrollToAnchor(let id):
            scrollToAnchor(id)
        case .openDocument(let url):
            openDocument(at: url)
        case .cancel:
            break
        }
        return .cancel
    }

    /// Never create extra web views (target=_blank, window.open); the policy above already routed the URL.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The renderer crashed or was reclaimed: reload the page; `ready` re-renders the latest text.
        isReady = false
        hasRendered = false
        renderPending = false
        webView.load(URLRequest(url: SchemeURL.indexURL))
    }

    private func scrollToAnchor(_ id: String) {
        let literal = Self.jsString(id)
        run("(function(id){var e=document.getElementById(id)||document.getElementsByName(id)[0];if(e){e.scrollIntoView(true);}})(\(literal))")
    }

    private func openDocument(at url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            NSSound.beep()
            return
        }
        // Hands this window's Files root to the window that opens (PLAN.md §12.2).
        FolderRoots.shared.open(url, fromWindow: webView.window)
    }

    // MARK: - Configuration helpers

    /// A configuration with the `diptych://` scheme registered. Also used by the off-screen export view.
    static func makeConfiguration(schemeHandler: DiptychSchemeHandler) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(schemeHandler, forURLScheme: SchemeURL.scheme)
        return config
    }

    /// Creates a second, independent web view that can serve `diptych://` URLs for the current document.
    /// Used by the exporter's off-screen fallback. The caller owns the returned handler for as long as
    /// the web view lives (the configuration retains it too).
    func makeAuxiliaryWebView(frame: NSRect) -> WKWebView {
        let handler = DiptychSchemeHandler()
        handler.documentFolder = schemeHandler.documentFolder
        return WKWebView(frame: frame, configuration: Self.makeConfiguration(schemeHandler: handler))
    }

    /// Makes the web view transparent (or opaque again). `drawsBackground` is a long-standing but
    /// unofficial key, so check it exists before using it.
    private static func setDrawsBackground(_ draws: Bool, on webView: WKWebView) {
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:")) {
            webView.setValue(draws, forKey: "drawsBackground")
        }
        webView.underPageBackgroundColor = draws ? .windowBackgroundColor : .clear
    }
}

/// A web view whose context menu has no navigation items (the preview never navigates).
private final class PreviewWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let hidden: Set<String> = [
            "WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward",
            "WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierOpenLinkInNewWindow",
            "WKMenuItemIdentifierDownloadLinkedFile", "WKMenuItemIdentifierDownloadImage",
            "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierOpenFrameInNewWindow",
        ]
        for item in menu.items where hidden.contains(item.identifier?.rawValue ?? "") {
            menu.removeItem(item)
        }
    }
}
