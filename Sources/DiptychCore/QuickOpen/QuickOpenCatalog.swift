import Foundation

/// One file Quick Open can offer.
public struct QuickOpenItem: Sendable, Hashable {
    public var url: URL
    /// The file name, e.g. `notes.md`.
    public var name: String
    /// The folder as shown: relative to the search root (`docs/guides`, empty for the root itself), or
    /// with `~` for the home folder when the file is outside the root.
    public var folder: String
    /// From Recent Documents.
    public var isRecent: Bool

    public init(url: URL, name: String, folder: String, isRecent: Bool) {
        self.url = url
        self.name = name
        self.folder = folder
        self.isRecent = isRecent
    }

    /// The path as shown, used for tie-breaking.
    public var displayPath: String { folder.isEmpty ? name : folder + "/" + name }
}

/// An item plus its text prepared for matching (done once, not on every keystroke).
public struct QuickOpenCandidate: Sendable {
    public let item: QuickOpenItem
    let text: FuzzyMatcher.Text

    public init(_ item: QuickOpenItem) {
        self.item = item
        self.text = FuzzyMatcher.Text(name: item.name, folder: item.folder)
    }
}

/// Everything Quick Open can search: Recent Documents first, then the files found under the root.
/// A file that is both recent and under the root appears once, as recent, with its folder relative to the root.
public struct QuickOpenCatalog: Sendable {
    public let root: URL?
    public private(set) var candidates: [QuickOpenCandidate] = []
    private var seen: Set<String> = []
    private let resolvedRootPath: String?

    public init(root: URL?, recents: [URL]) {
        self.root = root
        let resolvedRoot = root.map { Self.key(for: $0) }
        self.resolvedRootPath = resolvedRoot
        for url in recents {
            let key = Self.key(for: url)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            let folderKey = (key as NSString).deletingLastPathComponent
            let folder: String
            if let resolvedRoot, folderKey == resolvedRoot {
                folder = ""
            } else if let resolvedRoot, folderKey.hasPrefix(resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/") {
                folder = String(folderKey.dropFirst(resolvedRoot.count).drop(while: { $0 == "/" }))
            } else {
                folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            }
            candidates.append(QuickOpenCandidate(QuickOpenItem(url: url, name: url.lastPathComponent,
                                                               folder: folder, isRecent: true)))
        }
    }

    /// Adds files from `FolderScanner`, skipping any already listed as recent.
    public mutating func add(_ files: [FolderScanner.File]) {
        candidates.reserveCapacity(candidates.count + files.count)
        for file in files {
            if let resolvedRootPath {
                var key = resolvedRootPath
                if !file.folder.isEmpty { key += (key.hasSuffix("/") ? "" : "/") + file.folder }
                key += (key.hasSuffix("/") ? "" : "/") + file.url.lastPathComponent
                if seen.contains(key) { continue }
                seen.insert(key)
            }
            candidates.append(QuickOpenCandidate(QuickOpenItem(url: file.url, name: file.url.lastPathComponent,
                                                               folder: file.folder, isRecent: false)))
        }
    }

    /// The identity of a file for de-duplication: standardised, with symlinks resolved.
    static func key(for url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

public struct QuickOpenResult: Sendable, Equatable {
    public var item: QuickOpenItem
    public var match: FuzzyMatch
}

public struct QuickOpenRanking: Sendable, Equatable {
    public var results: [QuickOpenResult]
    /// All matching files, of which `results` holds at most the limit.
    public var totalMatches: Int
}

/// Orders Quick Open's results.
///
/// - Empty query: the catalog's own order (recent documents, then the folder's files), up to `limit`.
/// - Otherwise: by `FuzzyMatcher` score (recent documents get `recentBonus`), then shorter displayed path,
///   then the path alphabetically (case-insensitive, then exact), then the full file path. The order never
///   depends on the order of the input.
public enum QuickOpenRanker {
    public static let defaultLimit = 50
    public static let recentBonus = 8

    public static func rank(_ query: String, in candidates: [QuickOpenCandidate], limit: Int = defaultLimit,
                            isCancelled: () -> Bool = { false }) -> QuickOpenRanking {
        let prepared = FuzzyMatcher.Query(query)
        if prepared.isEmpty {
            let results = candidates.prefix(limit).map { QuickOpenResult(item: $0.item, match: FuzzyMatch(score: 0)) }
            return QuickOpenRanking(results: results, totalMatches: candidates.count)
        }

        var matches: [QuickOpenResult] = []
        for (index, candidate) in candidates.enumerated() {
            if index % 256 == 0, isCancelled() { break }
            guard var match = FuzzyMatcher.match(prepared, candidate.text) else { continue }
            if candidate.item.isRecent { match.score += recentBonus }
            matches.append(QuickOpenResult(item: candidate.item, match: match))
        }
        matches.sort(by: precedes)
        return QuickOpenRanking(results: Array(matches.prefix(limit)), totalMatches: matches.count)
    }

    static func precedes(_ a: QuickOpenResult, _ b: QuickOpenResult) -> Bool {
        if a.match.score != b.match.score { return a.match.score > b.match.score }
        let pa = a.item.displayPath, pb = b.item.displayPath
        let la = pa.utf16.count, lb = pb.utf16.count
        if la != lb { return la < lb }
        let fa = pa.lowercased(), fb = pb.lowercased()
        if fa != fb { return fa < fb }
        if pa != pb { return pa < pb }
        return a.item.url.path < b.item.url.path
    }
}
