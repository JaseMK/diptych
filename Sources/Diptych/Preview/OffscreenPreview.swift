import AppKit
import WebKit
import DiptychCore

/// Forwards script messages to a closure that must not retain its owner strongly, so the
/// WKWebView → configuration → content controller → handler chain never cycles back to the owner.
@MainActor
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    var handler: (@MainActor (Any) -> Void)?

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        handler?(message.body)
    }
}

enum OffscreenPreviewError: LocalizedError {
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .timedOut(let what): return "The preview did not finish \(what)."
        }
    }
}

/// A second copy of the preview page in an invisible window, used for printing and PDF export when
/// the live preview cannot be printed (collapsed pane, zero-sized view, non-default zoom).
///
/// It loads the same `diptych://app/index.html` and renders the same Markdown, so it uses the same
/// renderer, URL rewriting and `print.css` as the visible preview.
@MainActor
final class OffscreenPreview: NSObject {
    let webView: WKWebView
    private let window: NSWindow
    private let proxy = WeakScriptMessageHandler()
    private let schemeHandler = DiptychSchemeHandler()
    private var isReady = false
    private var hasRendered = false
    /// Block remote content like the window this copy prints for (PLAN.md §11.2). Set before `load`.
    var blocksRemoteContent = false

    /// - Parameters:
    ///   - documentFolder: folder used to resolve relative images and links.
    ///   - size: initial size of the page in points (layout width = `size.width`).
    init(documentFolder: URL?, size: NSSize) {
        schemeHandler.documentFolder = documentFolder
        let config = PreviewController.makeConfiguration(schemeHandler: schemeHandler)
        config.userContentController.add(proxy, name: PreviewController.messageHandlerName)
        webView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)

        // Borderless, never key, parked far off-screen, but "ordered in" so WebKit treats the view as live.
        window = OffscreenWindow(contentRect: NSRect(x: -30000, y: -30000, width: size.width, height: size.height),
                                 styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.hasShadow = false
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        window.contentView = webView
        super.init()
        proxy.handler = { [weak self] body in self?.handle(body) }
    }

    isolated deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: PreviewController.messageHandlerName)
        window.orderOut(nil)
        window.contentView = nil
    }

    func close() {
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: PreviewController.messageHandlerName)
        window.orderOut(nil)
    }

    /// Loads the preview page, renders `markdown`, and waits until images have loaded.
    func load(markdown: String, timeout: Duration = .seconds(15)) async throws {
        window.orderFront(nil)
        if blocksRemoteContent, let list = await RemoteContentRuleList.list() {
            webView.configuration.userContentController.add(list)   // before the page loads
        }
        webView.load(URLRequest(url: SchemeURL.indexURL))
        try await wait(timeout: timeout, what: "loading") { self.isReady }
        if blocksRemoteContent { _ = try? await webView.evaluateJavaScript("Diptych.setRemoteContentBlocked(true)") }
        await applyStyle()   // print and PDF use the chosen style (PreviewController+Styles.swift)
        _ = try? await webView.evaluateJavaScript("Diptych.render(\(JSLiteral.string(markdown)))")
        try await wait(timeout: timeout, what: "rendering") { self.hasRendered }

        // Let every image finish (or fail) so the printed pages are complete, but never hang on one.
        let script = """
        await Promise.race([
          Promise.all(Array.from(document.images).map(function (i) {
            return i.complete ? null : new Promise(function (r) { i.onload = i.onerror = r; });
          })),
          new Promise(function (r) { setTimeout(r, 8000); })
        ]);
        return true;
        """
        _ = try? await webView.callAsyncJavaScript(script, contentWorld: .page)
    }

    private func handle(_ body: Any) {
        switch PreviewMessage(body: body) {
        case .ready: isReady = true
        case .rendered: hasRendered = true
        default: break
        }
    }

    private func wait(timeout: Duration, what: String, until condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { throw OffscreenPreviewError.timedOut(what) }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}

private final class OffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
