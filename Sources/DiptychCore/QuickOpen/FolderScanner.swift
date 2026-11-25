import Foundation

/// Finds the Markdown files in a folder and its subfolders for Quick Open (PLAN.md §10.2).
///
/// The scanner does not care where its root comes from: today it is the front document's folder, later
/// it can be the Open Folder sidebar's root.
///
/// - Breadth-first, and each folder's entries are sorted by name, so the same tree always gives the same
///   order and the shallowest files come first when a limit cuts the list short.
/// - Skips hidden files and folders, `.git`, `node_modules`, `.build`, `build`, `DerivedData`, and
///   packages or bundles (`.app`, `.textbundle`, …).
/// - Never follows symlinked folders, so symlink loops can't trap it. Symlinked Markdown files are
///   listed when their target is a file.
/// - Stops descending after `maxDepth` levels of folders and stops after `maxFiles` files, and says so.
///
/// `scan` is synchronous; run it off the main thread. It reports files in batches as it goes.
public struct FolderScanner: Sendable {
    public static let defaultMaxDepth = 8
    public static let defaultMaxFiles = 5_000

    /// Folder names that are never searched (compared case-insensitively).
    public static let skippedFolderNames: Set<String> = [".git", "node_modules", ".build", "build", "deriveddata"]

    /// One Markdown file found by the scanner.
    public struct File: Sendable, Equatable {
        public var url: URL
        /// The folder relative to the root, with `/` separators; empty for files directly in the root.
        public var folder: String

        public init(url: URL, folder: String) {
            self.url = url
            self.folder = folder
        }
    }

    public struct Summary: Sendable, Equatable {
        public var fileCount = 0
        /// The scan stopped at `maxFiles` and there were more files.
        public var hitFileLimit = false
        /// At least one folder deeper than `maxDepth` was not searched.
        public var hitDepthLimit = false
        public var cancelled = false

        public init() {}
    }

    /// How many folder levels below the root are searched. 0 searches only the root itself.
    public var maxDepth: Int
    public var maxFiles: Int
    /// How many files to collect before calling `onBatch`.
    public var batchSize: Int

    public init(maxDepth: Int = defaultMaxDepth, maxFiles: Int = defaultMaxFiles, batchSize: Int = 200) {
        self.maxDepth = maxDepth
        self.maxFiles = maxFiles
        self.batchSize = max(1, batchSize)
    }

    public static func isSkippedFolder(named name: String) -> Bool {
        name.hasPrefix(".") || skippedFolderNames.contains(name.lowercased())
    }

    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey, .isRegularFileKey]

    /// Scans `root`. `onBatch` is called on the calling thread with each batch of files, in order, and once
    /// more at the end if any files are left over. `isCancelled` is checked before each folder.
    @discardableResult
    public func scan(_ root: URL, isCancelled: () -> Bool = { false }, onBatch: ([File]) -> Void) -> Summary {
        var summary = Summary()
        var pending: [File] = []
        let fm = FileManager.default

        func flush() {
            guard !pending.isEmpty else { return }
            onBatch(pending)
            pending.removeAll(keepingCapacity: true)
        }

        // (folder URL, folder path relative to root, depth). Depth 0 is the root.
        var queue: [(URL, String, Int)] = [(root, "", 0)]
        var head = 0
        scanning: while head < queue.count {
            if isCancelled() { summary.cancelled = true; break }
            let (dir, relative, depth) = queue[head]
            head += 1

            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: Self.keys,
                                                            options: [.skipsHiddenFiles]) else { continue }
            let named = entries.map { ($0.lastPathComponent, $0) }.sorted { a, b in
                let order = a.0.compare(b.0, options: [.caseInsensitive, .numeric])
                return order == .orderedSame ? a.0 < b.0 : order == .orderedAscending
            }
            for (name, entry) in named {
                if name.hasPrefix(".") { continue }
                guard let values = try? entry.resourceValues(forKeys: Set(Self.keys)) else { continue }
                if values.isHidden == true { continue }
                let url = dir.appendingPathComponent(name)

                if values.isSymbolicLink == true {
                    // Only symlinked files; never descend into a symlinked folder.
                    guard SchemeURL.isMarkdownFile(url) else { continue }
                    let target = url.resolvingSymlinksInPath()
                    guard let targetValues = try? target.resourceValues(forKeys: [.isRegularFileKey]),
                          targetValues.isRegularFile == true else { continue }
                } else if values.isDirectory == true {
                    if values.isPackage == true || Self.isSkippedFolder(named: name) { continue }
                    if depth >= maxDepth { summary.hitDepthLimit = true; continue }
                    queue.append((url, relative.isEmpty ? name : relative + "/" + name, depth + 1))
                    continue
                } else if values.isRegularFile != true || !SchemeURL.isMarkdownFile(url) {
                    continue
                }

                if summary.fileCount >= maxFiles { summary.hitFileLimit = true; break scanning }
                pending.append(File(url: url, folder: relative))
                summary.fileCount += 1
                if pending.count >= batchSize { flush() }
            }
        }
        flush()
        return summary
    }
}
