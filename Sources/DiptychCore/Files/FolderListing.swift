import Foundation

/// What one folder shows in the Files sidebar (PLAN.md §12.3). Pure and synchronous: run `list` off the
/// main thread.
///
/// Rules:
/// - Lists sub-folders and Markdown files (`SchemeURL.isMarkdownFile`). Everything else is left out.
/// - Leaves out hidden items (name starting with "." or the hidden flag), packages and bundles (`.app`,
///   `.textbundle`, …) and folders `FolderScanner.isSkippedFolder(named:)` skips (`.git`, `node_modules`, …).
/// - A symlink to a Markdown file is listed under the link's name, kind `.file`, with `openURL` set to the
///   resolved target (so opening it doesn't open the same file twice). A symlink to a folder is listed with
///   kind `.symlinkedFolder` (shown, never expanded: no loops). Broken symlinks and symlinks to anything
///   else are left out.
/// - Folders (both kinds) come first, then files; each group in Finder order (`localizedStandardCompare`,
///   ties broken by plain `<` so the order is total).
/// - At most `maxEntries` entries are returned, after filtering and sorting; `omittedCount` says how many
///   more there were.
public struct FolderListing: Sendable, Equatable {
    public static let defaultMaxEntries = 2_000

    public struct Entry: Sendable, Hashable {
        public enum Kind: Sendable, Hashable { case folder, symlinkedFolder, file }

        /// The item's own URL: the listed folder's URL plus `name` (symlinks not resolved).
        public var url: URL
        /// The file or folder name as shown.
        public var name: String
        public var kind: Kind
        /// What to open. For a symlinked Markdown file, the resolved target; otherwise `url`.
        public var openURL: URL

        public init(url: URL, name: String, kind: Kind, openURL: URL) {
            self.url = url
            self.name = name
            self.kind = kind
            self.openURL = openURL
        }

        public var isFolder: Bool { kind != .file }
    }

    public var entries: [Entry]
    /// Entries beyond `maxEntries` that were left out.
    public var omittedCount: Int

    public init(entries: [Entry], omittedCount: Int = 0) {
        self.entries = entries
        self.omittedCount = omittedCount
    }

    /// Lists `folder`. Throws the file system's error when the folder itself can't be read.
    public static func list(_ folder: URL, maxEntries: Int = defaultMaxEntries) throws -> FolderListing {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .isHiddenKey, .isRegularFileKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                               options: [.skipsHiddenFiles])
        let keySet = Set(keys)
        var folders: [Entry] = []
        var files: [Entry] = []

        for entry in urls {
            let name = entry.lastPathComponent
            if name.hasPrefix(".") { continue }
            guard let values = try? entry.resourceValues(forKeys: keySet) else { continue }
            if values.isHidden == true { continue }
            let url = folder.appendingPathComponent(name)

            if values.isSymbolicLink == true {
                let target = url.resolvingSymlinksInPath()
                // A broken link has no target values and is left out.
                guard let targetValues = try? target.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isRegularFileKey])
                else { continue }
                if targetValues.isDirectory == true {
                    if targetValues.isPackage == true || FolderScanner.isSkippedFolder(named: name) { continue }
                    folders.append(Entry(url: url, name: name, kind: .symlinkedFolder, openURL: url))
                } else if targetValues.isRegularFile == true, SchemeURL.isMarkdownFile(url) {
                    files.append(Entry(url: url, name: name, kind: .file, openURL: target))
                }
            } else if values.isDirectory == true {
                if values.isPackage == true || FolderScanner.isSkippedFolder(named: name) { continue }
                folders.append(Entry(url: url, name: name, kind: .folder, openURL: url))
            } else if values.isRegularFile == true, SchemeURL.isMarkdownFile(url) {
                files.append(Entry(url: url, name: name, kind: .file, openURL: url))
            }
        }

        folders.sort { finderOrder($0.name, $1.name) }
        files.sort { finderOrder($0.name, $1.name) }
        let all = folders + files
        let limit = max(0, maxEntries)
        return FolderListing(entries: Array(all.prefix(limit)), omittedCount: max(0, all.count - limit))
    }

    /// Finder order for a group of names (used by `list`; public for tests).
    public static func finderOrder(_ a: String, _ b: String) -> Bool {
        switch a.localizedStandardCompare(b) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return a < b
        }
    }
}
