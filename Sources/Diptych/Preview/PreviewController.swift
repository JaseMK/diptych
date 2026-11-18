// PHASE 0 STUB — replaced by workstream C. Keep the public surface (PLAN.md §3.5).
import AppKit
import WebKit
import DiptychCore

@MainActor
final class PreviewController: NSObject, PreviewScrolling, WKScriptMessageHandler {
    /// Set by WindowModel.
    weak var sync: PaneSyncing?

    let webView: WKWebView
    /// The view to place in the split.
    var view: NSView { webView }

    private var isReady = false
    private var pendingMarkdown: String?

    override init() {
        let config = WKWebViewConfiguration()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        // NOTE: the real controller must not retain itself via the content controller (use a weak proxy).
        config.userContentController.add(self, name: "diptych")
        if let dir = Bundle.main.url(forResource: "preview", withExtension: nil) {
            webView.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
        }
    }

    /// Folder of the open document (nil when untitled). Used to resolve relative images.
    func setDocumentURL(_ url: URL?) {}

    /// Debounced render, for typing.
    func render(_ markdown: String) { renderNow(markdown) }

    /// Immediate render, for first load and revert.
    func renderNow(_ markdown: String) {
        guard isReady else { pendingMarkdown = markdown; return }
        webView.evaluateJavaScript("Diptych.render(\(Self.jsString(markdown)))")
    }

    /// Zoom the rendered text (1.0 = actual size).
    func setZoom(_ scale: CGFloat) { webView.pageZoom = scale }

    func scroll(to position: SourcePosition) {
        guard isReady else { return }
        webView.evaluateJavaScript("Diptych.scrollToLine(\(position.line))")
    }

    /// Body HTML for export: sanitised, highlighted, original URLs (Diptych.renderForExport).
    func exportBodyHTML(for markdown: String) async throws -> String {
        let result = try await webView.evaluateJavaScript("Diptych.renderForExport(\(Self.jsString(markdown)))")
        return result as? String ?? ""
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let msg = PreviewMessage(body: message.body) else { return }
        switch msg {
        case .ready:
            isReady = true
            if let md = pendingMarkdown { pendingMarkdown = nil; renderNow(md) }
        case .rendered: sync?.previewDidRender()
        case .scroll(let pos): sync?.previewDidScroll(to: pos)
        }
    }

    /// Encodes a Swift string as a safe JavaScript string literal.
    static func jsString(_ s: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [s])
        let array = String(decoding: data, as: UTF8.self)
        return String(array.dropFirst().dropLast())
    }
}
