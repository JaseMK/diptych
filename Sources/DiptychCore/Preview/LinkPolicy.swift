import Foundation

/// What the preview host should do with a navigation (PLAN.md §3.4).
public enum LinkAction: Equatable, Sendable {
    /// Let the web view proceed (only the app's own page load).
    case allow
    /// Hand the URL to the user's default app and cancel the navigation.
    case openExternally(URL)
    /// Scroll to the element with this id (or `name`) inside the preview and cancel the navigation.
    case scrollToAnchor(String)
    /// Open this local Markdown file as a new Diptych document and cancel the navigation.
    case openDocument(URL)
    /// Cancel the navigation.
    case cancel
}

public enum LinkPolicy {
    /// Decides a navigation request.
    ///
    /// - Parameters:
    ///   - url: the requested URL.
    ///   - isLinkActivation: true when the user clicked a link (as opposed to a programmatic load).
    ///   - documentFolder: folder of the open document, used to resolve `diptych://doc/` links.
    public static func classify(_ url: URL?, isLinkActivation: Bool, documentFolder: URL?) -> LinkAction {
        guard let url, let scheme = url.scheme?.lowercased() else { return .cancel }

        switch scheme {
        case "http", "https", "mailto":
            return isLinkActivation ? .openExternally(url) : .cancel

        case "file":
            return isLinkActivation && SchemeURL.isMarkdownFile(url) ? .openDocument(url.standardizedFileURL) : .cancel

        case SchemeURL.scheme:
            return classifyAppScheme(url, isLinkActivation: isLinkActivation, documentFolder: documentFolder)

        default:
            return .cancel
        }
    }

    private static func classifyAppScheme(_ url: URL, isLinkActivation: Bool, documentFolder: URL?) -> LinkAction {
        guard let host = SchemeURL.host(of: url) else { return .cancel }
        let path = SchemeURL.decodedPath(of: url)
        let fragment = URLComponents(url: url, resolvingAgainstBaseURL: false)?.fragment

        switch host {
        case .app:
            let isIndex = path.isEmpty || path == "/" || path == "/index.html"
            guard isIndex else { return .cancel }
            if isLinkActivation {
                // `<a href="#x">` resolved against the app page.
                if let fragment, !fragment.isEmpty { return .scrollToAnchor(fragment) }
                return .cancel
            }
            return fragment == nil ? .allow : .cancel

        case .doc:
            // `<a href="#x">` resolves to `diptych://doc/#x` because of the page's <base>.
            if path.isEmpty || path == "/" {
                if isLinkActivation, let fragment, !fragment.isEmpty { return .scrollToAnchor(fragment) }
                return .cancel
            }
            guard isLinkActivation,
                  let file = SchemeURL.documentResource(path: path, folder: documentFolder),
                  SchemeURL.isMarkdownFile(file) else { return .cancel }
            return .openDocument(file)

        case .file:
            guard isLinkActivation,
                  let file = SchemeURL.absoluteFile(path: path),
                  SchemeURL.isMarkdownFile(file) else { return .cancel }
            return .openDocument(file)

        case .style:
            // Style sheets and their fonts are sub-resources: never a page to navigate to.
            return .cancel
        }
    }
}
