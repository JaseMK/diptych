import Foundation

/// Pure mapping between `diptych://` URLs and local file URLs (PLAN.md §2 decision 4).
///
/// - `diptych://app/<p>`   → a file inside the bundled `preview` resources folder (`..` is rejected).
/// - `diptych://doc/<p>`   → a file relative to the open document's folder (percent-decoded).
/// - `diptych://file/<abs>`→ an absolute local file path.
/// - `diptych://style/<p>` → a file inside the user's Styles folder (PLAN.md §11.1; same rules as `app`).
public enum SchemeURL {
    public static let scheme = "diptych"

    /// The page the preview host loads.
    public static let indexURL = URL(string: "diptych://app/index.html")!

    public enum Host: String, Sendable {
        case app, doc, file, style
    }

    /// The host of a `diptych://` URL, or nil for other schemes / unknown hosts.
    public static func host(of url: URL) -> Host? {
        guard url.scheme?.lowercased() == scheme, let host = url.host?.lowercased() else { return nil }
        return Host(rawValue: host)
    }

    /// The percent-decoded path of a URL (no query or fragment). Empty when there is none.
    public static func decodedPath(of url: URL) -> String {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "" }
        return components.path
    }

    /// Resolves any `diptych://` URL to a local file URL, or nil if it is malformed, unsafe,
    /// or (for `doc`) there is no document folder.
    ///
    /// - Parameters:
    ///   - resourcesRoot: the bundled `preview` folder that `diptych://app/` maps to.
    ///   - documentFolder: the folder containing the open document, nil when untitled.
    ///   - stylesFolder: the user's Styles folder that `diptych://style/` maps to; nil serves nothing there.
    public static func resolve(_ url: URL, resourcesRoot: URL, documentFolder: URL?, stylesFolder: URL? = nil) -> URL? {
        guard let host = host(of: url) else { return nil }
        let path = decodedPath(of: url)
        switch host {
        case .app: return appResource(path: path, root: resourcesRoot)
        case .doc: return documentResource(path: path, folder: documentFolder)
        case .file: return absoluteFile(path: path)
        case .style: return styleResource(path: path, folder: stylesFolder)
        }
    }

    /// `diptych://style/<path>`: a user style sheet, or a font or image beside it, inside the Styles folder.
    /// The same rules as `app` (no `..`, no backslashes, must stay inside the folder), except that an empty
    /// path is never served: there is no index file.
    public static func styleResource(path: String, folder: URL?) -> URL? {
        guard let folder, path.contains(where: { $0 != "/" }) else { return nil }
        return appResource(path: path, root: folder)
    }

    /// `diptych://app/<path>`. An empty path or "/" maps to `index.html`. Any `..` component is rejected,
    /// and the result must stay inside `root`.
    public static func appResource(path: String, root: URL) -> URL? {
        guard !path.contains("\0") else { return nil }
        var components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if components.isEmpty { components = ["index.html"] }
        var result = root
        for component in components {
            if component == ".." || component.contains("\\") { return nil }
            if component == "." { continue }
            // preview.js sends parent-folder segments as "^^" because WebKit strips "..".
            if component == "^^" || component == ".." { result.deleteLastPathComponent(); continue }
            result = result.appendingPathComponent(component)
        }
        // Belt and braces: the standardised result must still be inside the root.
        let rootPath = root.standardizedFileURL.path
        let resultPath = result.standardizedFileURL.path
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        guard resultPath.hasPrefix(prefix) else { return nil }
        return result.standardizedFileURL
    }

    /// `diptych://doc/<path>`: relative to the document's folder. nil when the document is untitled.
    /// `.` and `..` components are resolved (a link may legitimately point at `../images/a.png`).
    public static func documentResource(path: String, folder: URL?) -> URL? {
        guard let folder, !path.contains("\0") else { return nil }
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty else { return nil }   // the folder itself is never served
        var result = folder
        for component in components {
            if component == "." { continue }
            // preview.js sends parent-folder segments as "^^" because WebKit strips "..".
            if component == "^^" || component == ".." { result.deleteLastPathComponent(); continue }
            result = result.appendingPathComponent(component)
        }
        return result.standardizedFileURL
    }

    /// `diptych://file/<absolute path>`. The path must be absolute once the leading slash is restored.
    public static func absoluteFile(path: String) -> URL? {
        guard !path.contains("\0") else { return nil }
        let trimmed = path.drop(while: { $0 == "/" })
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: "/" + trimmed).standardizedFileURL
    }

    // MARK: - MIME types

    private static let mimeTypes: [String: String] = [
        "html": "text/html; charset=utf-8", "htm": "text/html; charset=utf-8",
        "js": "text/javascript; charset=utf-8", "mjs": "text/javascript; charset=utf-8",
        "css": "text/css; charset=utf-8",
        "json": "application/json; charset=utf-8", "map": "application/json; charset=utf-8",
        "txt": "text/plain; charset=utf-8", "md": "text/markdown; charset=utf-8",
        "markdown": "text/markdown; charset=utf-8",
        "xml": "application/xml; charset=utf-8", "wasm": "application/wasm",
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
        "svg": "image/svg+xml", "webp": "image/webp", "avif": "image/avif", "ico": "image/x-icon",
        "bmp": "image/bmp", "tif": "image/tiff", "tiff": "image/tiff", "heic": "image/heic",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        "pdf": "application/pdf",
        "mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
        "mp3": "audio/mpeg", "m4a": "audio/mp4", "wav": "audio/wav", "ogg": "audio/ogg",
    ]

    /// MIME type for a file extension (case-insensitive, no dot). Unknown → `application/octet-stream`.
    public static func mimeType(forExtension ext: String) -> String {
        mimeTypes[ext.lowercased()] ?? "application/octet-stream"
    }

    public static func mimeType(for url: URL) -> String {
        mimeType(forExtension: url.pathExtension)
    }

    // MARK: - Markdown files

    /// Extensions Diptych opens as Markdown (same list as Info.plist).
    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn"]

    public static func isMarkdownFile(_ url: URL) -> Bool {
        markdownExtensions.contains(url.pathExtension.lowercased())
    }
}
