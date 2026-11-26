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
///
/// A file that is both recent and under the root appears once, as recent, with its folder relative to the
/// root. Files are identified by their path with symlinks resolved; a symlink with a different name from
/// its target stays listed under its own name (it opens the target). Recent documents can be set before or
/// after the folder's files arrive (checking that they still exist happens in the background).
public struct QuickOpenCatalog: Sendable {
    public let root: URL?
    private var recents: [QuickOpenCandidate] = []
    private var recentKeys: Set<String> = []
    /// `key` is the file's identity when it should be hidden behind a recent document with that identity.
    private var files: [(key: String?, candidate: QuickOpenCandidate)] = []
    private let resolvedRootPath: String?

    public init(root: URL?, recents: [URL] = []) {
        self.root = root
        self.resolvedRootPath = root.map { Self.key(for: $0) }
        setRecents(recents)
    }

    /// Recent documents first, then the folder's files that aren't also recent.
    public var candidates: [QuickOpenCandidate] {
        recents + files.lazy.filter { $0.key.map { !recentKeys.contains($0) } ?? true }.map(\.candidate)
    }

    /// Replaces the recent documents (in order, most recent first; duplicates are dropped).
    public mutating func setRecents(_ urls: [URL]) {
        recents = []
        recentKeys = []
        for url in urls {
            let key = Self.key(for: url)
            guard !recentKeys.contains(key) else { continue }
            recentKeys.insert(key)
            let folderKey = (key as NSString).deletingLastPathComponent
            let folder: String
            if let root = resolvedRootPath, folderKey == root {
                folder = ""
            } else if let root = resolvedRootPath, folderKey.hasPrefix(root.hasSuffix("/") ? root : root + "/") {
                folder = String(folderKey.dropFirst(root.count).drop(while: { $0 == "/" }))
            } else {
                folder = (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
            }
            recents.append(QuickOpenCandidate(QuickOpenItem(url: url, name: url.lastPathComponent,
                                                            folder: folder, isRecent: true)))
        }
    }

    /// Adds files from `FolderScanner`.
    public mutating func add(_ files: [FolderScanner.File]) {
        self.files.reserveCapacity(self.files.count + files.count)
        for file in files {
            let key: String
            if file.isSymbolicLink || resolvedRootPath == nil {
                key = Self.key(for: file.url)
            } else {
                // Files reached without symlinks live at root/folder/name; no file system call needed.
                var path = resolvedRootPath!
                if !file.folder.isEmpty { path += (path.hasSuffix("/") ? "" : "/") + file.folder }
                key = path + (path.hasSuffix("/") ? "" : "/") + file.name
            }
            let hideKey = (key as NSString).lastPathComponent == file.name ? key : nil
            self.files.append((hideKey, QuickOpenCandidate(QuickOpenItem(url: file.url, name: file.name,
                                                                      folder: file.folder, isRecent: false))))
        }
    }

    /// The identity of a file for de-duplication: standardised, with symlinks resolved.
    public static func key(for url: URL) -> String {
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
