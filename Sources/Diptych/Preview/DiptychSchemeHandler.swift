import Foundation
import WebKit
import DiptychCore

/// Serves `diptych://app/…` (bundled preview assets), `diptych://doc/…` (files beside the open document)
/// and `diptych://file/…` (absolute local files, for images).
///
/// Everything is answered synchronously inside `start`, so there is never an in-flight task to
/// cancel when WebKit calls `stop`.
@MainActor
final class DiptychSchemeHandler: NSObject, WKURLSchemeHandler {
    /// Folder of the open document; nil when untitled. Updated by `PreviewController`.
    var documentFolder: URL?

    private let resourcesRoot: URL?

    /// - Parameter resourcesRoot: folder that `diptych://app/` maps to. Defaults to
    ///   `Bundle.main.resourceURL/preview`.
    init(resourcesRoot: URL? = Bundle.main.resourceURL?.appendingPathComponent("preview", isDirectory: true)) {
        self.resourcesRoot = resourcesRoot
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let requestURL = urlSchemeTask.request.url
        guard let requestURL, let root = resourcesRoot,
              let fileURL = SchemeURL.resolve(requestURL, resourcesRoot: root, documentFolder: documentFolder,
                                              stylesFolder: StyleLibrary.folderURL)
        else {
            fail(urlSchemeTask, url: requestURL, status: 404)
            return
        }

        // Never serve directories (or anything that is not a regular file).
        guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe)
        else {
            fail(urlSchemeTask, url: requestURL, status: 404)
            return
        }

        let headers = [
            "Content-Type": SchemeURL.mimeType(for: fileURL),
            "Content-Length": String(data.count),
            "Cache-Control": "no-cache",
            "Access-Control-Allow-Origin": "*",
        ]
        respond(urlSchemeTask, url: requestURL, status: 200, headers: headers, body: data)
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // Nothing to cancel: every request is completed synchronously in `start`.
    }

    private func fail(_ task: any WKURLSchemeTask, url: URL?, status: Int) {
        respond(task, url: url ?? SchemeURL.indexURL, status: status,
                headers: ["Content-Type": "text/plain; charset=utf-8", "Content-Length": "0"], body: Data())
    }

    private func respond(_ task: any WKURLSchemeTask, url: URL, status: Int, headers: [String: String], body: Data) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(body)
        task.didFinish()
    }
}
