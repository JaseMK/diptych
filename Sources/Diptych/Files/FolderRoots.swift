// Root folders for the Files sidebar (PLAN.md §12.2): handing a window's root to the windows it opens,
// the recent roots list, and finding a window's model.
import AppKit
import Combine
import DiptychCore

@MainActor
final class FolderRoots: ObservableObject {
    static let shared = FolderRoots()

    private let models = NSHashTable<WindowModel>.weakObjects()
    /// Roots waiting for the window about to open a file, keyed by the file's normalized path. They expire,
    /// so a file that was already open (no new window takes the root) doesn't leave one behind.
    private var pending: [String: (root: URL, time: Date)] = [:]
    /// The root for the next untitled window (File ▸ Open Folder… with no window open).
    private var pendingUntitled: (root: URL, time: Date)?
    private static let pendingLifetime: TimeInterval = 10

    // MARK: Windows

    func register(_ model: WindowModel) { models.add(model) }

    /// The model of the document window `window`, if it is one.
    func model(for window: NSWindow?) -> WindowModel? {
        guard let window else { return nil }
        return models.allObjects.first { $0.window === window }
    }

    // MARK: Opening files

    /// Opens `url` (a Markdown file) as a document. A new window for it takes `root` as its root when the
    /// file is inside it. A file that's already open has its window or tab brought forward.
    func open(_ url: URL, from root: URL?) {
        let url = url.resolvingSymlinksInPath()
        let key = Self.key(url)
        if let root { pending[key] = (root, Date()) }
        Task { @MainActor in
            do {
                let (document, wasOpen) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                // No new window took the root: don't leave it for the next time the file opens.
                if wasOpen { self.pending[key] = nil }
                document.showWindows()
            } catch {
                let nsError = error as NSError
                if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError { return }
                NSApp.presentError(error)
            }
        }
    }

    /// Opens `url` from the document window `window`, which passes on its root.
    func open(_ url: URL, fromWindow window: NSWindow?) {
        open(url, from: model(for: window)?.folderRoot)
    }

    /// The root a new window was handed for `file` (or, for an untitled document, by Open Folder…).
    func takePendingRoot(for file: URL?) -> URL? {
        let now = Date()
        pending = pending.filter { now.timeIntervalSince($0.value.time) < Self.pendingLifetime }
        guard let file else {
            defer { pendingUntitled = nil }
            guard let entry = pendingUntitled, now.timeIntervalSince(entry.time) < Self.pendingLifetime else { return nil }
            return entry.root
        }
        return pending.removeValue(forKey: Self.key(file))?.root
    }

    private static func key(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    // MARK: Recent roots

    /// Published so every window's root bar menu lists roots chosen in any window since it was drawn.
    @Published private(set) var recentRoots: [URL] =
        (UserDefaults.standard.stringArray(forKey: Preferences.recentFolderRoots) ?? [])
            .map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// Records a root the user chose (Choose Folder…, Set as Root, Open Folder…).
    func noteChosen(_ root: URL) {
        let updated = FolderRootPolicy.addingRecentRoot(root, to: recentRoots)
        UserDefaults.standard.set(updated.map(\.path), forKey: Preferences.recentFolderRoots)
        recentRoots = updated
    }

    /// A recent root was renamed or moved (seen through a window whose file was inside it): keep its place in
    /// the list under the new name.
    func recentRootMoved(from old: URL, to new: URL) {
        guard recentRoots.contains(where: { FolderRootPolicy.sameFolder($0, old) }) else { return }
        let updated = recentRoots.map { FolderRootPolicy.sameFolder($0, old) ? new : $0 }
        UserDefaults.standard.set(updated.map(\.path), forKey: Preferences.recentFolderRoots)
        recentRoots = updated
    }

    /// The user set `root` for `model`'s window (Set as Root, the root bar's menu).
    func setRoot(_ root: URL, for model: WindowModel) {
        noteChosen(root)
        model.setFolderRoot(root)
    }

    // MARK: Choosing a folder

    /// File ▸ Open Folder… and the sidebar's Choose Folder…: asks for a folder, then sets it as the root of
    /// `model`'s window, or of a new untitled document when there is no window.
    func chooseFolder(for model: WindowModel?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose a folder to show in the Files sidebar."
        if let root = model?.folderRoot ?? model?.fileURL?.deletingLastPathComponent() {
            panel.directoryURL = root
        }
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            UserDefaults.standard.set(SidebarTab.files.rawValue, forKey: Preferences.sidebarTab)
            UserDefaults.standard.set(true, forKey: Preferences.showOutline)
            if let model {
                self.setRoot(url, for: model)
            } else {
                self.noteChosen(url)
                self.pendingUntitled = (url, Date())
                NSDocumentController.shared.newDocument(nil)
            }
        }
        if let window = model?.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }
}
