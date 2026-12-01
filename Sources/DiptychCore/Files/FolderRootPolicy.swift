import Foundation

/// How a window picks the root folder of its Files sidebar, and the recent-roots list (PLAN.md §12.2).
///
/// Paths are compared after `resolvingSymlinksInPath().standardizedFileURL` (so `/var/x` and `/private/var/x`
/// match), component by component (so `/a/bc` is not inside `/a/b`). URLs handed back keep the caller's
/// spelling: the root as given, and folders built from it by appending path components.
public enum FolderRootPolicy {
    public static let maxRecentRoots = 10

    /// The root for a new window.
    ///
    /// 1. `inherited` (the root of the window the file was opened from), if it contains `file` and exists.
    /// 2. Otherwise the deepest root in `recentRoots` that contains `file` and exists.
    /// 3. Otherwise `file`'s own folder.
    ///
    /// For an untitled document (`file == nil`): `inherited` if it exists, else nil. A root "contains" a file
    /// when the file is anywhere below it. `exists` is injectable for tests and says whether a folder exists.
    public static func root(forFile file: URL?, inherited: URL?, recentRoots: [URL],
                            exists: (URL) -> Bool = FolderRootPolicy.folderExists) -> URL? {
        fatalError("FolderRootPolicy.root: implemented by the DiptychCore workstream (PLAN.md §12.5)")
    }

    /// `recent` with `root` moved or added to the front: no duplicates (by normalized path), at most
    /// `maxRecentRoots`, newest first.
    public static func addingRecentRoot(_ root: URL, to recent: [URL]) -> [URL] {
        fatalError("FolderRootPolicy.addingRecentRoot: implemented by the DiptychCore workstream (PLAN.md §12.5)")
    }

    /// Whether `item` is `folder` itself or anywhere below it.
    public static func contains(_ folder: URL, _ item: URL) -> Bool {
        fatalError("FolderRootPolicy.contains: implemented by the DiptychCore workstream (PLAN.md §12.5)")
    }

    /// The folders to expand to reveal `file` in a tree rooted at `root`: from the root's child down to the
    /// file's own folder, built as `root` + components (empty when the file sits directly in `root`).
    /// Nil when `file` is not inside `root`.
    public static func revealChain(for file: URL, under root: URL) -> [URL]? {
        fatalError("FolderRootPolicy.revealChain: implemented by the DiptychCore workstream (PLAN.md §12.5)")
    }

    /// The folders enclosing `root`, nearest first, up to and including `/`. Empty for `/` itself. Used by
    /// the root bar's menu to go up.
    public static func enclosingFolders(of root: URL) -> [URL] {
        fatalError("FolderRootPolicy.enclosingFolders: implemented by the DiptychCore workstream (PLAN.md §12.5)")
    }

    public static func folderExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
