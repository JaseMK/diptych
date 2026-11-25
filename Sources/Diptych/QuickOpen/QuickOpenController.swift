import AppKit
import DiptychCore

/// File ▸ Quick Open… (⇧⌘O, PLAN.md §10.2): find a Markdown file by typing part of its name, then open it.
///
/// Searches Recent Documents and, when a document is in front, the Markdown files in that document's
/// folder and its subfolders. The folder is scanned off the main thread, so the panel opens at once and
/// the list fills in as files are found; ranking also runs off the main thread, and a newer keystroke
/// cancels an older ranking.
///
/// The root folder is just a URL handed to `FolderScanner`; a future Open Folder sidebar can pass its own.
@MainActor
final class QuickOpenController {
    static let shared = QuickOpenController()

    private lazy var panel: QuickOpenPanel = {
        let panel = QuickOpenPanel()
        panel.onQueryChange = { [weak self] _ in self?.rank(keepSelection: false) }
        panel.onOpen = { [weak self] url in self?.open(url) }
        panel.onDismiss = { [weak self] in self?.dismiss() }
        // Clicking in another app closes the panel.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        return panel
    }()

    private var catalog = QuickOpenCatalog(root: nil, recents: [])
    private var scanTask: Task<Void, Never>?
    private var scanSummary: FolderScanner.Summary?
    private var rankTask: Task<Void, Never>?
    /// Bumped for each new scan and each new ranking, so late results from an old one are dropped.
    private var scanGeneration = 0
    private var rankGeneration = 0
    private var rankInFlight = false
    private var rankAgain = false
    private var totalMatches = 0

    private init() {}

    // MARK: - Showing and hiding

    func show() {
        if panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            panel.searchField.selectText(nil)
            return
        }
        let front = Self.frontDocumentWindow(excluding: panel)
        let root = Self.frontDocumentFolder(window: front)
        let recents = NSDocumentController.shared.recentDocumentURLs.filter {
            $0.isFileURL && SchemeURL.isMarkdownFile($0) && FileManager.default.fileExists(atPath: $0.path)
        }
        catalog = QuickOpenCatalog(root: root, recents: recents)
        panel.rootName = root?.lastPathComponent ?? ""
        scanSummary = nil

        if let root {
            panel.setPlaceholder("Open Markdown file in “\(root.lastPathComponent)” or recent")
        } else {
            panel.setPlaceholder("Open recent Markdown file")
        }
        panel.position(over: front)
        // Keep the last query, selected, like Xcode's Open Quickly: typing replaces it.
        rank(keepSelection: false)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel.searchField)
        panel.searchField.selectText(nil)
        startScan(root)
    }

    func dismiss() {
        guard panel.isVisible else { return }
        scanTask?.cancel()
        scanTask = nil
        rankTask?.cancel()
        rankInFlight = false
        rankAgain = false
        panel.orderOut(nil)
    }

    // MARK: - Scanning

    private func startScan(_ root: URL?) {
        scanTask?.cancel()
        scanGeneration += 1
        let generation = scanGeneration
        guard let root else {
            scanSummary = FolderScanner.Summary()
            updateStatus()
            return
        }
        updateStatus()
        let scanner = FolderScanner()
        scanTask = Task.detached(priority: .userInitiated) { [weak self] in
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
        guard generation == scanGeneration else { return }
        catalog.add(batch)
        rank(keepSelection: true)
    }

    private func finishScan(_ summary: FolderScanner.Summary, generation: Int) {
        guard generation == scanGeneration else { return }
        scanSummary = summary
        scanTask = nil
        updateStatus()
    }

    // MARK: - Ranking

    /// Ranks the catalog for the current query off the main thread. While one ranking is running, new
    /// scan results only mark it to run again; a new query cancels it and starts over.
    private func rank(keepSelection: Bool) {
        if keepSelection, rankInFlight {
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
            await self?.apply(ranking, generation: generation, keepSelection: keepSelection)
        }
    }

    private func apply(_ ranking: QuickOpenRanking, generation: Int, keepSelection: Bool) {
        guard generation == rankGeneration else { return }
        rankInFlight = false
        totalMatches = ranking.totalMatches
        panel.show(ranking.results, keepSelection: keepSelection)
        updateStatus()
        if rankAgain { rank(keepSelection: true) }
    }

    private func updateStatus() {
        let scanning = catalog.root != nil && scanSummary == nil
        let shown = min(totalMatches, QuickOpenRanker.defaultLimit)
        var parts: [String] = []

        if let root = catalog.root {
            let name = root.lastPathComponent
            if scanning {
                parts.append("Searching “\(name)”…")
            } else if let summary = scanSummary {
                let count = summary.fileCount.formatted()
                parts.append("\(count) Markdown file\(summary.fileCount == 1 ? "" : "s") in “\(name)”")
                if summary.hitFileLimit {
                    parts.append("stopped at \(FolderScanner.defaultMaxFiles.formatted()) files, so some are missing")
                }
                if summary.hitDepthLimit {
                    parts.append("folders more than \(FolderScanner.defaultMaxDepth) levels deep were skipped")
                }
            }
        } else {
            parts.append("No document open: showing recent documents only")
        }
        if totalMatches > shown {
            parts.append("showing \(shown) of \(totalMatches.formatted()) matches")
        }
        panel.setStatus(parts.joined(separator: " · "))

        if panel.query.trimmingCharacters(in: .whitespaces).isEmpty {
            panel.setEmptyMessage(scanning ? "Searching…" : "No recent or nearby Markdown files")
        } else {
            panel.setEmptyMessage(scanning ? "Searching…" : "No matching files")
        }
    }

    // MARK: - Opening

    private func open(_ url: URL) {
        dismiss()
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

    /// The front document window: the main window, else the key window (never the panel).
    private static func frontDocumentWindow(excluding panel: NSWindow) -> NSWindow? {
        if let window = NSApp.mainWindow, window !== panel, window.isVisible { return window }
        if let window = NSApp.keyWindow, window !== panel, window.isVisible { return window }
        return NSApp.orderedWindows.first { $0 !== panel && $0.isVisible && $0.representedURL != nil }
    }

    /// The folder of the document in front, or nil when no saved document is open.
    private static func frontDocumentFolder(window: NSWindow?) -> URL? {
        if let url = NSDocumentController.shared.currentDocument?.fileURL, url.isFileURL {
            return url.deletingLastPathComponent()
        }
        if let url = window?.representedURL, url.isFileURL {
            return url.deletingLastPathComponent()
        }
        return nil
    }
}
