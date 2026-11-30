import Foundation

/// Settings ▸ Load remote content (PLAN.md §11.2). Stored as its raw value under `remoteContent`.
public enum RemoteContentSetting: String, CaseIterable, Sendable {
    /// Load `http(s)` images and other sub-resources in every document.
    case always
    /// Block them in downloaded files (those with the quarantine attribute). The default.
    case notInDownloaded
    /// Block them in every document.
    case never

    public static let `default` = RemoteContentSetting.notInDownloaded

    /// Tolerant decoding of the stored string: anything missing or unknown is the default.
    public init(stored: String?) {
        self = stored.flatMap(RemoteContentSetting.init(rawValue:)) ?? .default
    }
}

/// Remote content blocking in the preview: whether a window blocks, and the content rule list that
/// does it. The app compiles `ruleListJSON` once per launch (WKContentRuleListStore) and installs it on
/// a preview's user content controller before the page loads.
public enum RemoteContentPolicy {
    /// Extended attribute set by browsers, Mail, AirDrop and Messages on files they save.
    public static let quarantineAttribute = "com.apple.quarantine"

    /// Identifier of the compiled rule list in the content rule list store.
    public static let ruleListIdentifier = "com.diptych.block-remote-content"

    /// Message type the page posts after each render: `{type: "remote-content", count}`.
    public static let messageType = "remote-content"

    /// Whether a window blocks remote content.
    ///
    /// - Parameters:
    ///   - setting: the user's setting.
    ///   - isQuarantined: the document file has the quarantine attribute (ignored for untitled ones).
    ///   - isUntitled: the document has no file yet. It cannot have been downloaded, so "Not in
    ///     downloaded files" never blocks it; "Never" still does (that setting means every document).
    ///   - allowedForWindow: the user chose Load Remote Content in this window. Overrides everything.
    public static func shouldBlock(setting: RemoteContentSetting, isQuarantined: Bool, isUntitled: Bool,
                                   allowedForWindow: Bool) -> Bool {
        if allowedForWindow { return false }
        switch setting {
        case .always: return false
        case .never: return true
        case .notInDownloaded: return !isUntitled && isQuarantined
        }
    }

    /// True when the file at `url` carries the quarantine attribute. False for a missing file or a
    /// non-file URL.
    public static func isQuarantined(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            return getxattr(path, quarantineAttribute, nil, 0, 0, 0) >= 0
        }
    }

    /// The bar and View ▸ Load Remote Content apply only when something was actually held back.
    public static func hasBlockedContent(isBlocking: Bool, remoteCount: Int) -> Bool {
        isBlocking && remoteCount > 0
    }

    /// The count from a `{type: "remote-content", count}` page message; nil for any other message.
    public static func remoteCount(fromMessage body: Any) -> Int? {
        guard let dict = body as? [String: Any], dict["type"] as? String == messageType else { return nil }
        return max(0, (dict["count"] as? NSNumber)?.intValue ?? 0)
    }

    /// Resource types blocked from `http:` and `https:`. Never `document` (the page itself, and link
    /// clicks, which the navigation policy routes to the default browser) and never `popup`. `raw`
    /// covers fetch, XHR, WebSocket and other loads on every supported WebKit.
    public static let blockedResourceTypes = ["image", "style-sheet", "script", "font", "raw", "svg-document", "media"]

    /// WKContentRuleList source: block every `http(s)` sub-resource, and `http(s)` frames inside the
    /// page (a child-frame document), but not the top-level document.
    public static let ruleListJSON: String = {
        let types = blockedResourceTypes.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        [\
        {"trigger":{"url-filter":"^https?:","resource-type":[\(types)]},"action":{"type":"block"}},\
        {"trigger":{"url-filter":"^https?:","resource-type":["document"],"load-context":["child-frame"]},"action":{"type":"block"}}\
        ]
        """
    }()
}
