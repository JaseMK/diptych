// The Files sidebar's tree for one root folder (PLAN.md §12.3, §12.4). One FileTree per root, shared by
// every window showing that root, so expansion is the same in each tab and each folder is listed once.
import AppKit
import Combine
import DiptychCore

@MainActor
final class FileTree: ObservableObject {
    /// One row: a folder, a Markdown file, or a note shown inside a folder ("No Markdown files", "N more").
    final class Node {
        enum Kind { case folder, symlinkedFolder, file, note }

        let url: URL
        let name: String
        let kind: Kind
        /// What to open (the resolved target for a symlinked file).
        let openURL: URL
        /// Resolved, standardized path, for matching file-system events. Folders only.
        let resolvedPath: String?
        fileprivate(set) weak var parent: Node?

        /// Nil until the folder is listed.
        fileprivate(set) var children: [Node]?
        fileprivate(set) var omittedCount = 0
        fileprivate(set) var error: String?
        fileprivate var loadGeneration = 0
        fileprivate(set) var isLoading = false

        fileprivate init(url: URL, name: String, kind: Kind, openURL: URL, resolvedPath: String?, parent: Node?) {
            self.url = url
            self.name = name
            self.kind = kind
            self.openURL = openURL
            self.resolvedPath = resolvedPath
            self.parent = parent
        }

        var isExpandable: Bool { kind == .folder }

        /// Rows shown under this folder: its children plus any notes.
        fileprivate(set) var rows: [Node] = []
    }

    enum Change {
        /// The whole tree changed (the root was listed again or failed).
        case all
        /// One folder's rows changed.
        case folder(Node)
        /// Folders were expanded or collapsed (possibly in another window).
        case expansion
    }

    let root: URL
    let rootNode: Node
    /// Set when the root itself can't be listed.
    @Published private(set) var rootError: String?
    /// The root has been listed and has no folders or Markdown files.
    @Published private(set) var rootIsEmpty = false
    /// Paths (`Node.url.path`) of expanded folders, shared by every window showing this root.
    private(set) var expanded: Set<String> = []

    private var observers: [UUID: (Change) -> Void] = [:]
    private var subscription: FolderEvents.Subscription?
    private var volumeObservers: [NSObjectProtocol] = []
    private var loadWaiters: [ObjectIdentifier: [() -> Void]] = [:]

    private init(root: URL) {
        self.root = root
        let resolved = FolderEvents.normalize(root.path)   // spelled as FolderEvents reports paths
        rootNode = Node(url: root, name: root.lastPathComponent, kind: .folder, openURL: root,
                        resolvedPath: resolved, parent: nil)
        subscription = FolderEvents.shared.subscribe(root: root) { [weak self] change in
            self?.filesChanged(change)
        }
        observeVolumes()
        load(rootNode)
    }

    isolated deinit {
        subscription?.cancel()
        for observer in volumeObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    /// FSEvents says nothing when the root's volume is ejected, so the tree would keep showing files that are
    /// gone. Re-list everything when that volume goes (showing "Can't show this folder") or comes back.
    private func observeVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didUnmountNotification, NSWorkspace.didMountNotification] {
            volumeObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
                MainActor.assumeIsolated {
                    guard let self, let volume, FolderRootPolicy.contains(volume, self.root) else { return }
                    self.reloadAll()
                }
            })
        }
    }

    // MARK: Sharing

    private static var trees: [String: WeakTree] = [:]
    private struct WeakTree { weak var tree: FileTree? }

    /// The tree for `root`, shared while anyone holds it.
    static func tree(for root: URL) -> FileTree {
        let key = root.standardizedFileURL.path
        if let existing = trees[key]?.tree { return existing }
        trees = trees.filter { $0.value.tree != nil }
        let tree = FileTree(root: root)
        trees[key] = WeakTree(tree: tree)
        return tree
    }

    // MARK: Observing

    func observe(_ handler: @escaping (Change) -> Void) -> UUID {
        let token = UUID()
        observers[token] = handler
        return token
    }

    func removeObserver(_ token: UUID) { observers[token] = nil }

    private func notify(_ change: Change) {
        for handler in Array(observers.values) { handler(change) }
    }

    // MARK: Expansion

    func isExpanded(_ node: Node) -> Bool { expanded.contains(node.url.path) }

    func setExpanded(_ node: Node, _ isExpanded: Bool) {
        guard node.isExpandable else { return }
        let key = node.url.path
        guard expanded.contains(key) != isExpanded else { return }
        if isExpanded {
            expanded.insert(key)
            if node.children == nil { load(node) }
        } else {
            expanded.remove(key)
        }
        notify(.expansion)
    }

    // MARK: Listing

    /// Lists `node` in the background (again, if it was listed before). Later results replace earlier
    /// ones; an older listing that finishes late is dropped.
    func load(_ node: Node) {
        guard node.isExpandable else { return }
        node.loadGeneration += 1
        let generation = node.loadGeneration
        let url = node.url
        if node.children == nil { node.isLoading = true }
        Task { [weak self] in
            let result = await Self.list(url)
            guard let self, node.loadGeneration == generation else { return }
            self.apply(result, to: node)
        }
    }

    /// Lists a folder off the main thread (a privacy prompt can block it until answered).
    nonisolated private static func list(_ url: URL) async -> Result<FolderListing, Error> {
        await Task.detached(priority: .userInitiated) { Result { try FolderListing.list(url) } }.value
    }

    /// Calls `done` once `node` has been listed (at once if it already has).
    func whenLoaded(_ node: Node, _ done: @escaping () -> Void) {
        if node.children != nil || node.error != nil { done(); return }
        loadWaiters[ObjectIdentifier(node), default: []].append(done)
        if !node.isLoading { load(node) }
    }

    private func apply(_ result: Result<FolderListing, Error>, to node: Node) {
        node.isLoading = false
        switch result {
        case .success(let listing):
            node.error = nil
            // Keep existing nodes (same name and kind) so rows keep their identity, selection and expansion.
            var old: [String: Node] = [:]
            for child in node.children ?? [] { old[child.name] = child }
            node.children = listing.entries.map { entry in
                let kind: Node.Kind = switch entry.kind {
                case .folder: .folder
                case .symlinkedFolder: .symlinkedFolder
                case .file: .file
                }
                if let existing = old[entry.name], existing.kind == kind, existing.openURL == entry.openURL {
                    return existing
                }
                let resolved = kind == .folder ? node.resolvedPath.map { $0 == "/" ? "/" + entry.name : $0 + "/" + entry.name } : nil
                return Node(url: entry.url, name: entry.name, kind: kind, openURL: entry.openURL,
                            resolvedPath: resolved, parent: node)
            }
            node.omittedCount = listing.omittedCount
            // Folders that went away are no longer expanded.
            let gone = Set(old.keys).subtracting(listing.entries.map(\.name))
            for name in gone { if let child = old[name] { forgetExpansion(below: child) } }
            // Folders still marked expanded (the root or a folder came back, or listing failed once) are
            // listed now, or they would show expanded and empty.
            for child in node.children ?? [] where child.isExpandable && child.children == nil && !child.isLoading
                && expanded.contains(child.url.path) {
                load(child)
            }
        case .failure(let error):
            node.error = error.localizedDescription
            node.children = nil
        }
        node.rows = rows(for: node)
        if node === rootNode {
            if rootError != node.error { rootError = node.error }
            let empty = node.children?.isEmpty == true
            if rootIsEmpty != empty { rootIsEmpty = empty }
            notify(.all)
        } else {
            notify(.folder(node))
        }
        if let waiters = loadWaiters.removeValue(forKey: ObjectIdentifier(node)) {
            for waiter in waiters { waiter() }
        }
    }

    private func rows(for node: Node) -> [Node] {
        func note(_ text: String) -> Node {
            Node(url: node.url.appendingPathComponent(".note-\(text)"), name: text, kind: .note,
                 openURL: node.url, resolvedPath: nil, parent: node)
        }
        if let error = node.error { return node === rootNode ? [] : [note(error)] }
        guard let children = node.children else { return [] }
        if children.isEmpty { return node === rootNode ? [] : [note("No Markdown files")] }
        var rows = children
        if node.omittedCount > 0 {
            rows.append(note("\(node.omittedCount.formatted()) more not shown"))
        }
        return rows
    }

    private func forgetExpansion(below node: Node) {
        let prefix = node.url.path
        expanded = expanded.filter { $0 != prefix && !$0.hasPrefix(prefix + "/") }
    }

    // MARK: Finding

    /// The child of `folder` with this name, if listed.
    func child(named name: String, in folder: Node) -> Node? {
        folder.children?.first { $0.name == name }
    }

    /// Lists and expands each folder on the way from the root to `file`, then calls `done` with the file's
    /// row (nil if it isn't in the tree, e.g. not inside the root).
    func reveal(_ file: URL, done: @escaping (Node?) -> Void) {
        guard let chain = FolderRootPolicy.revealChain(for: file, under: root) else { done(nil); return }
        let names = chain.map(\.lastPathComponent)
        func step(_ folder: Node, _ remaining: ArraySlice<String>) {
            whenLoaded(folder) { [weak self] in
                guard let self else { return }
                guard let name = remaining.first else {
                    done(self.child(named: file.lastPathComponent, in: folder))
                    return
                }
                guard let next = self.child(named: name, in: folder), next.isExpandable else { done(nil); return }
                if !self.isExpanded(next) { self.setExpanded(next, true) }
                step(next, remaining.dropFirst())
            }
        }
        step(rootNode, names[...])
    }

    // MARK: File-system changes

    private func filesChanged(_ change: FolderEvents.Change) {
        if change.everything {
            reloadAll()
            return
        }
        var stack = [rootNode]
        while let node = stack.popLast() {
            guard node.children != nil || node.error != nil else { continue }
            if let path = node.resolvedPath, change.folders.contains(path) { load(node) }
            stack.append(contentsOf: (node.children ?? []).filter(\.isExpandable))
        }
    }

    /// Lists the root and every folder listed so far again.
    func reloadAll() {
        var stack = [rootNode]
        while let node = stack.popLast() {
            guard node === rootNode || node.children != nil || node.error != nil else { continue }
            load(node)
            stack.append(contentsOf: (node.children ?? []).filter(\.isExpandable))
        }
    }
}
