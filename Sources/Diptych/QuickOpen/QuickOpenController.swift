import AppKit
import DiptychCore

/// File ▸ Quick Open… (⇧⌘O, PLAN.md §10.2): find a Markdown file by typing part of its name, then open it.
///
/// Searches Recent Documents and, when a document is open, the Markdown files in the front document's
/// folder and its subfolders. Nothing slow happens on the main thread: checking that recent documents
/// still exist, scanning the folder and ranking all run in the background, so the panel opens at once and
/// the list fills in as files are found. A newer keystroke cancels an older ranking.
///
/// Every piece of background work carries a generation number; `show()` and `dismiss()` bump them, so
/// late results from a closed panel (or an earlier opening of it) are dropped.
///
/// The root folder is just a URL handed to `FolderScanner`; a future Open Folder sidebar can pass its own.
@MainActor
final class QuickOpenController {
    static let shared = QuickOpenController()

    private lazy var panel: QuickOpenPanel = {
        let panel = QuickOpenPanel()
        panel.onQueryChange = { [weak self] _ in self?.rank(restart: true) }
        panel.onReturn = { [weak self] in self?.returnPressed() }
        panel.onOpen = { [weak self] url in self?.open(url) }
        panel.onDismiss = { [weak self] in self?.dismiss() }
        // Switching to another app (including a macOS privacy prompt) closes the panel.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        return panel
    }()

    private var catalog = QuickOpenCatalog(root: nil)
    private var recentsTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var rankTask: Task<Void, Never>?
    /// Bumped by `show()` and `dismiss()`: recent documents and scan batches from another opening are dropped.
    private var sessionGeneration = 0
    /// Bumped by each new ranking and by `dismiss()`: only the latest ranking is shown.
    private var rankGeneration = 0
    private var rankInFlight = false
    private var rankAgain = false
    private var recentsLoaded = false
    private var scanSummary: FolderScanner.Summary?
    private var totalMatches = 0
    /// The query the listed results belong to; nil until the first ranking after the panel opens.
    private var shownQuery: String?
    /// Return was pressed before the results for the current query arrived: open the top result
    /// (or the one the user moved to) as soon as they do.
    private var openWhenRanked = false

    private init() {}

    // MARK: - Showing and hiding

    func show() {
        if panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            panel.searchField.selectText(nil)
            return
        }
        let (front, root) = frontWindowAndFolder()
        sessionGeneration += 1
        let generation = sessionGeneration
        catalog = QuickOpenCatalog(root: root)
        recentsLoaded = false
        scanSummary = nil
        totalMatches = 0
        shownQuery = nil
        openWhenRanked = false
        rankInFlight = false
        rankAgain = false

        // No rows from the last opening may be shown (or opened) before this opening's first ranking.
        panel.reset()
        panel.rootName = root?.lastPathComponent ?? ""
        if let root {
            panel.setPlaceholder("Open Markdown file in “\(root.lastPathComponent)” or recent")
        } else {
            panel.setPlaceholder("Open recent Markdown file")
        }
        panel.position(over: front)
        updateStatus()
        // Keep the last query, selected, like Xcode's Open Quickly: typing replaces it.
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel.searchField)
        panel.searchField.selectText(nil)

        loadRecents(generation: generation)
        startScan(root, generation: generation)
    }

    func dismiss() {
        guard panel.isVisible else { return }
        sessionGeneration += 1
        rankGeneration += 1
        recentsTask?.cancel()
        scanTask?.cancel()
        rankTask?.cancel()
        recentsTask = nil
        scanTask = nil
        rankTask = nil
        rankInFlight = false
        rankAgain = false
        openWhenRanked = false
        panel.orderOut(nil)
    }

    // MARK: - Recent documents and scanning

    /// Checks in the background that recent documents still exist (a recent file on an unreachable network
    /// share must not freeze ⇧⌘O), then adds them ahead of the folder's files.
    private func loadRecents(generation: Int) {
        let urls = NSDocumentController.shared.recentDocumentURLs.filter { $0.isFileURL && SchemeURL.isMarkdownFile($0) }
        recentsTask = Task.detached(priority: .userInitiated) { [weak self] in
            let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
            if Task.isCancelled { return }
            await self?.receiveRecents(existing, generation: generation)
        }
    }

    private func receiveRecents(_ urls: [URL], generation: Int) {
        guard generation == sessionGeneration, panel.isVisible else { return }
        catalog.setRecents(urls)
        recentsLoaded = true
        recentsTask = nil
        rank()   // also settles a pending Return once its ranking arrives
    }

    private func startScan(_ root: URL?, generation: Int) {
        guard let root else {
            scanSummary = FolderScanner.Summary()
            return
        }
        let scanner = FolderScanner()
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
            // If listing a folder raises a macOS privacy prompt, this thread waits for the answer while the
            // prompt deactivates the app and closes the panel; the scan then sees it was cancelled and stops.
            let summary = scanner.scan(root, isCancelled: { Task.isCancelled }) { batch in
                // DispatchQueue.main keeps the batches in order.
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.receive(batch, generation: generation) }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.finishScan(summary, generation: generation) }
            }
        }
    }

    private func receive(_ batch: [FolderScanner.File], generation: Int) {
        guard generation == sessionGeneration, panel.isVisible else { return }
        catalog.add(batch)
        rank()
    }

    private func finishScan(_ summary: FolderScanner.Summary, generation: Int) {
        guard generation == sessionGeneration, panel.isVisible else { return }
        scanSummary = summary
        scanTask = nil
        updateStatus()
        if openWhenRanked { openPendingSelection() }
    }

    // MARK: - Ranking

    /// Ranks the catalog for the current query off the main thread. `restart` (a new query) cancels any
    /// ranking in progress; otherwise (more files arrived) a ranking in progress just runs once more after.
    private func rank(restart: Bool = false) {
        if !restart, rankInFlight {
            rankAgain = true
            return
        }
        rankTask?.cancel()
        rankGeneration += 1
        let generation = rankGeneration
        let query = panel.query
        let candidates = catalog.candidates
        rankInFlight = true
        rankAgain = false
        rankTask = Task.detached(priority: .userInitiated) { [weak self] in
            let ranking = QuickOpenRanker.rank(query, in: candidates, isCancelled: { Task.isCancelled })
            if Task.isCancelled { return }
            await self?.apply(ranking, query: query, generation: generation)
        }
    }

    private func apply(_ ranking: QuickOpenRanking, query: String, generation: Int) {
        guard generation == rankGeneration, panel.isVisible else { return }
        rankInFlight = false
        rankTask = nil
        totalMatches = ranking.totalMatches
        shownQuery = query
        panel.show(ranking.results)
        updateStatus()
        if rankAgain { rank() }
        if openWhenRanked, query == panel.query { openPendingSelection() }
    }

    /// Opens the result Return was pressed for. With nothing matching yet but files still loading, it keeps
    /// waiting; once everything has loaded and nothing matches, it beeps.
    private func openPendingSelection() {
        guard shownQuery == panel.query else { return }
        if panel.selectedURL == nil, isLoading || rankInFlight { return }
        openWhenRanked = false
        openSelection()
    }

    private var isLoading: Bool { (catalog.root != nil && scanSummary == nil) || !recentsLoaded }

    // MARK: - Status

    private func updateStatus() {
        let loading = isLoading
        let queryIsEmpty = panel.query.allSatisfy(\.isWhitespace)
        let shown = min(totalMatches, QuickOpenRanker.defaultLimit)
        var parts: [String] = []

        if let root = catalog.root {
            let name = "“\(root.lastPathComponent)”"
            if let summary = scanSummary {
                if let error = summary.rootError {
                    parts.append("Couldn’t search \(name): \(error)")
                } else {
                    let count = summary.fileCount.formatted()
                    parts.append("\(count) Markdown file\(summary.fileCount == 1 ? "" : "s") in \(name)")
                    if summary.hitFileLimit {
                        parts.append("stopped at \(FolderScanner.defaultMaxFiles.formatted()) files, so some are missing")
                    }
                    if summary.hitEntryLimit {
                        parts.append("stopped after \(FolderScanner.defaultMaxEntries.formatted()) items, so some files may be missing")
                    }
                    if summary.hitDepthLimit {
                        parts.append("folders more than \(FolderScanner.defaultMaxDepth) levels deep were skipped")
                    }
                }
            } else {
                parts.append("Searching \(name)…")
            }
        } else {
            parts.append("No document open: showing recent documents only")
        }
        if totalMatches > shown {
            let noun = queryIsEmpty ? "files" : "matches"
            parts.append("showing \(shown) of \(totalMatches.formatted()) \(noun)")
        }
        panel.setStatus(parts.joined(separator: " · "))

        if loading {
            panel.setEmptyMessage("Searching…")
        } else {
            panel.setEmptyMessage(queryIsEmpty ? "No recent or nearby Markdown files" : "No matching files")
        }
    }

    // MARK: - Opening

    /// Return opens the selected result, but only once the results are for what is in the search field.
    private func returnPressed() {
        if shownQuery == panel.query {
            openSelection()
        } else {
            openWhenRanked = true
        }
    }

    private func openSelection() {
        if let url = panel.selectedURL { open(url) } else { NSSound.beep() }
    }

    private func open(_ url: URL) {
        dismiss()
        // The real file, so a file reached through a symlink doesn't open a second window.
        let url = url.resolvingSymlinksInPath()
        Task { @MainActor in
            do {
                // Already open: NSDocumentController returns that document; showWindows brings its
                // window (or tab) to the front.
                let (document, _) = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
                document.showWindows()
            } catch {
                let nsError = error as NSError
                if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError { return }
                NSApp.presentError(error)
            }
        }
    }

    // MARK: - Front document

    /// The window to centre the panel over (the front window, whatever it is) and the folder to search
    /// (that of the frontmost window showing a saved document, so Settings or About in front doesn't hide
    /// the documents behind it).
    private func frontWindowAndFolder() -> (NSWindow?, URL?) {
        let windows = NSApp.orderedWindows.filter { $0 !== panel && $0.isVisible }
        let front = [NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 }.first { $0 !== panel && $0.isVisible }
            ?? windows.first
        let documentURL = windows.lazy.compactMap(Self.documentURL(of:)).first
            ?? NSDocumentController.shared.currentDocument?.fileURL
            ?? NSDocumentController.shared.documents.lazy.compactMap(\.fileURL).first
        let folder = documentURL.flatMap { $0.isFileURL ? $0.deletingLastPathComponent() : nil }
        return (front, folder)
    }

    private static func documentURL(of window: NSWindow) -> URL? {
        if let url = NSDocumentController.shared.document(for: window)?.fileURL, url.isFileURL { return url }
        if let url = window.representedURL, url.isFileURL { return url }
        return nil
    }
}
