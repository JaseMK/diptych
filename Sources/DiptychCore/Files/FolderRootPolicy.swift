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
        guard let file else {
            if let inherited, exists(inherited) { return inherited }
            return nil
        }
        if let inherited, contains(inherited, file), exists(inherited) { return inherited }
        var best: (url: URL, depth: Int)?
        for recent in recentRoots where contains(recent, file) && exists(recent) {
            let depth = components(recent).count
            if best == nil || depth > best!.depth { best = (recent, depth) }
        }
        if let best { return best.url }
        return file.deletingLastPathComponent()
    }

    /// `recent` with `root` moved or added to the front: no duplicates (by normalized path), at most
    /// `maxRecentRoots`, newest first.
    public static func addingRecentRoot(_ root: URL, to recent: [URL]) -> [URL] {
        var result = [root]
        var seen: [[String]] = [components(root)]
        for url in recent {
            let c = components(url)
            if seen.contains(c) { continue }
            seen.append(c)
            result.append(url)
        }
        return Array(result.prefix(maxRecentRoots))
    }

    /// Whether `item` is `folder` itself or anywhere below it.
    public static func contains(_ folder: URL, _ item: URL) -> Bool {
        isPrefix(components(folder), of: components(item))
    }

    /// The folders to expand to reveal `file` in a tree rooted at `root`: from the root's child down to the
    /// file's own folder, built as `root` + components (empty when the file sits directly in `root`).
    /// Nil when `file` is not inside `root`.
    public static func revealChain(for file: URL, under root: URL) -> [URL]? {
        let rootParts = components(root)
        let fileParts = components(file)
        guard isPrefix(rootParts, of: fileParts) else { return nil }
        // The folders between the root and the file: everything after the root except the file's own name.
        var chain: [URL] = []
        var current = root
        for part in fileParts[rootParts.count...].dropLast() {
            current = current.appendingPathComponent(part, isDirectory: true)
            chain.append(current)
        }
        return chain
    }

    /// Where `root` went when the open file inside it moved from `oldFile` to `newFile` and `root` itself is
    /// gone, i.e. the root folder (or a folder above it) was renamed or moved with the file in it. The file's
    /// folders below the root must be the same at the new place (its own name may change too); the new root is
    /// `newFile` minus those folders and its name. Nil when `oldFile` wasn't inside `root`, or the folders
    /// below the root don't match.
    public static func movedRoot(_ root: URL, file oldFile: URL, movedTo newFile: URL) -> URL? {
        let rootParts = components(root)
        let oldParts = components(oldFile)
        guard isPrefix(rootParts, of: oldParts), oldParts.count > rootParts.count else { return nil }
        let foldersBelowRoot = Array(oldParts[rootParts.count..<(oldParts.count - 1)])
        let newFolders = Array(components(newFile).dropLast())
        // `newFolders` starts with "/", which is never a useful root: leave at least one real folder above.
        guard newFolders.count > foldersBelowRoot.count + 1,
              Array(newFolders.suffix(foldersBelowRoot.count)) == foldersBelowRoot else { return nil }
        var moved = newFile.deletingLastPathComponent()
        for _ in foldersBelowRoot { moved = moved.deletingLastPathComponent() }
        return moved
    }

    /// Whether `a` and `b` name the same folder (after resolving symlinks and `/private`).
    public static func sameFolder(_ a: URL, _ b: URL) -> Bool { components(a) == components(b) }

    /// The folders enclosing `root`, nearest first, up to and including `/`. Empty for `/` itself. Used by
    /// the root bar's menu to go up.
    public static func enclosingFolders(of root: URL) -> [URL] {
        var result: [URL] = []
        var current = root.standardizedFileURL
        while current.path != "/" && !current.path.isEmpty {
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            result.append(parent)
            current = parent
        }
        return result
    }

    /// Path components after resolving symlinks and standardizing.
    private static func components(_ url: URL) -> [String] {
        var parts = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        // Foundation resolves /var to /private/var for paths that exist but not for ones that don't; drop
        // the "/private" so both spellings of the firmlinked system folders always compare equal.
        if parts.count > 2, parts[1] == "private", ["var", "etc", "tmp"].contains(parts[2]) {
            parts.remove(at: 1)
        }
        return parts
    }

    private static func isPrefix(_ prefix: [String], of path: [String]) -> Bool {
        path.count >= prefix.count && Array(path[0..<prefix.count]) == prefix
    }

    public static func folderExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
