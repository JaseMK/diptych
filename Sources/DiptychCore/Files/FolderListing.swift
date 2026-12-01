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
        fatalError("FolderListing.list: implemented by the DiptychCore workstream (PLAN.md §12.5)")
    }

    /// Finder order for a group of names (used by `list`; public for tests).
    public static func finderOrder(_ a: String, _ b: String) -> Bool {
        fatalError("FolderListing.finderOrder: implemented by the DiptychCore workstream (PLAN.md §12.5)")
    }
}
