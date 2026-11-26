import Foundation

/// Finds the Markdown files in a folder and its subfolders for Quick Open (PLAN.md §10.2).
///
/// The scanner does not care where its root comes from: today it is the front document's folder, later
/// it can be the Open Folder sidebar's root.
///
/// - Breadth-first, one level at a time, and each folder's entries are sorted by name, so the same tree
///   always gives the same order and the shallowest files come first when a limit cuts the list short.
/// - Skips hidden files and folders, `.git`, `node_modules`, `.build`, `build`, `DerivedData`, packages or
///   bundles (`.app`, `.textbundle`, …), and `excludedFolders` (by default `~/Library`, `/Volumes` and
///   the system folders, which only matter when the root is the home folder or above).
/// - Never follows symlinked folders, so symlink loops can't trap it. A symlinked Markdown file is listed
///   under the link's name and folder, with `url` set to the file it points to, so opening it doesn't
///   open the same file twice.
/// - Stops after `maxFiles` Markdown files or `maxEntries` folder entries of any kind, and doesn't go
///   more than `maxDepth` folders deep. Each limit is reported in the summary.
///
/// `scan` is synchronous; run it off the main thread. It reports files in batches as it goes.
public struct FolderScanner: Sendable {
    public static let defaultMaxDepth = 8
    public static let defaultMaxFiles = 5_000
    public static let defaultMaxEntries = 30_000

    /// Folder names that are never searched (compared case-insensitively).
    public static let skippedFolderNames: Set<String> = [".git", "node_modules", ".build", "build", "deriveddata"]

    /// Folders that are not searched when the root is above them: the user's Library (huge, and full of
    /// app data rather than notes), mounted volumes (possibly slow network shares) and the system folders.
    public static func defaultExcludedFolders(home: String = NSHomeDirectory()) -> Set<String> {
        var folders: Set<String> = ["/Volumes", "/System", "/Library", "/private", "/dev", "/cores",
                                    "/usr", "/bin", "/sbin", "/opt", "/Applications"]
        if !home.isEmpty { folders.insert((home as NSString).appendingPathComponent("Library")) }
        return folders
    }

    /// One Markdown file found by the scanner.
    public struct File: Sendable, Equatable {
        /// The file to open. For a symlink, the file it points to (symlinks resolved).
        public var url: URL
        /// The file name as listed in the folder (the link's own name for a symlink).
        public var name: String
        /// The folder relative to the root, with `/` separators; empty for files directly in the root.
        public var folder: String
        /// Listed through a symlink; `url` is the resolved target.
        public var isSymbolicLink: Bool

        public init(url: URL, name: String? = nil, folder: String, isSymbolicLink: Bool = false) {
            self.url = url
            self.name = name ?? url.lastPathComponent
            self.folder = folder
            self.isSymbolicLink = isSymbolicLink
        }
    }

    public struct Summary: Sendable, Equatable {
        public var fileCount = 0
        /// The scan stopped at `maxFiles` and there were more files.
        public var hitFileLimit = false
        /// The scan stopped after looking at `maxEntries` folder entries.
        public var hitEntryLimit = false
        /// At least one folder deeper than `maxDepth` was not searched.
        public var hitDepthLimit = false
        public var cancelled = false
        /// Set when the root folder itself could not be read (missing, not a folder, no permission).
        public var rootError: String?

        public init() {}

        /// The list may be missing files because a limit stopped the scan.
        public var isIncomplete: Bool { hitFileLimit || hitEntryLimit || hitDepthLimit }
    }

    /// How many folder levels below the root are searched. 0 searches only the root itself.
    public var maxDepth: Int
    public var maxFiles: Int
    /// How many folder entries (files and folders of any kind) are looked at before giving up.
    public var maxEntries: Int
    /// How many files to collect before calling `onBatch`.
    public var batchSize: Int
    /// Absolute, standardised folder paths that are never entered (the root itself is always scanned).
    public var excludedFolders: Set<String>

    public init(maxDepth: Int = defaultMaxDepth, maxFiles: Int = defaultMaxFiles,
                maxEntries: Int = defaultMaxEntries, batchSize: Int = 200,
                excludedFolders: Set<String> = defaultExcludedFolders()) {
        self.maxDepth = maxDepth
        self.maxFiles = maxFiles
        self.maxEntries = maxEntries
        self.batchSize = max(1, batchSize)
        self.excludedFolders = excludedFolders
    }

    public static func isSkippedFolder(named name: String) -> Bool {
        name.hasPrefix(".") || skippedFolderNames.contains(name.lowercased())
    }

    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey, .isRegularFileKey]

    /// Scans `root`. `onBatch` is called on the calling thread with each batch of files, in order, and once
    /// more at the end if any files are left over. `isCancelled` is checked before each folder entry.
    @discardableResult
    public func scan(_ root: URL, isCancelled: () -> Bool = { false }, onBatch: ([File]) -> Void) -> Summary {
        var summary = Summary()
        var pending: [File] = []
        var entriesSeen = 0
        let fm = FileManager.default
        let keySet = Set(Self.keys)

        func flush() {
            guard !pending.isEmpty else { return }
            onBatch(pending)
            pending.removeAll(keepingCapacity: true)
        }

        // One level at a time, so each finished level is freed. (folder URL, path relative to the root)
        var level: [(URL, String)] = [(root, "")]
        var depth = 0
        scanning: while !level.isEmpty {
            var next: [(URL, String)] = []
            for (dir, relative) in level {
                if isCancelled() { summary.cancelled = true; break scanning }
                let entries: [URL]
                do {
                    entries = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Self.keys,
                                                         options: [.skipsHiddenFiles])
                } catch {
                    if depth == 0 { summary.rootError = error.localizedDescription }
                    continue
                }
                let named = entries.map { ($0.lastPathComponent, $0) }.sorted { a, b in
                    let order = a.0.compare(b.0, options: [.caseInsensitive, .numeric])
                    return order == .orderedSame ? a.0 < b.0 : order == .orderedAscending
                }
                for (name, entry) in named {
                    if isCancelled() { summary.cancelled = true; break scanning }
                    if entriesSeen >= maxEntries { summary.hitEntryLimit = true; break scanning }
                    entriesSeen += 1

                    if name.hasPrefix(".") { continue }
                    guard let values = try? entry.resourceValues(forKeys: keySet) else { continue }
                    if values.isHidden == true { continue }
                    var url = dir.appendingPathComponent(name)
                    var isLink = false

                    if values.isSymbolicLink == true {
                        // Only symlinked files; never descend into a symlinked folder.
                        guard SchemeURL.isMarkdownFile(url) else { continue }
                        let target = url.resolvingSymlinksInPath()
                        guard let targetValues = try? target.resourceValues(forKeys: [.isRegularFileKey]),
                              targetValues.isRegularFile == true else { continue }
                        url = target
                        isLink = true
                    } else if values.isDirectory == true {
                        if values.isPackage == true || Self.isSkippedFolder(named: name) { continue }
                        if excludedFolders.contains(url.standardizedFileURL.path) { continue }
                        if depth >= maxDepth { summary.hitDepthLimit = true; continue }
                        next.append((url, relative.isEmpty ? name : relative + "/" + name))
                        continue
                    } else if values.isRegularFile != true || !SchemeURL.isMarkdownFile(url) {
                        continue
                    }

                    if summary.fileCount >= maxFiles { summary.hitFileLimit = true; break scanning }
                    pending.append(File(url: url, name: name, folder: relative, isSymbolicLink: isLink))
                    summary.fileCount += 1
                    if pending.count >= batchSize { flush() }
                }
            }
            level = next
            depth += 1
        }
        flush()
        return summary
    }
}
