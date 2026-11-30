import AppKit
import Observation
import DiptychCore

/// The user's styles folder (`~/Library/Application Support/Diptych/Styles`, PLAN.md §11.1): lists the
/// `*.css` files in it for the Style picker, and watches it so that adding, removing or renaming a file
/// updates the picker, and saving a style reloads it in every open preview that uses it.
///
/// The folder itself is watched for added, removed and renamed entries (atomic saves land here too); each
/// style file is also watched with a `FileWatcher`, for editors that save in place. Either kind of event
/// rescans the folder, and a file whose modification date changed (or that appeared or went) is reloaded.
@MainActor
@Observable
final class StyleLibrary {
    static let shared = StyleLibrary()

    /// The Styles folder. Made when the sample styles are installed, or on "Open Styles Folder…".
    nonisolated static let folderURL: URL = StyleCatalog.stylesFolder(
        applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true))

    /// The user styles in the folder, sorted by name.
    private(set) var userStyles: [StyleID] = []

    @ObservationIgnored private var folderSource: DispatchSourceFileSystemObject?
    @ObservationIgnored private var fileWatchers: [String: FileWatcher] = [:]
    @ObservationIgnored private var modificationDates: [String: Date] = [:]
    @ObservationIgnored private var hasScanned = false
    @ObservationIgnored private var samplesChecked = false
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private let previews = NSHashTable<PreviewController>.weakObjects()

    private init() {}

    // MARK: - The chosen style (for export and print, which have no preview of their own to ask)

    /// The style chosen in Settings.
    nonisolated static var chosenStyle: StyleID {
        let json = UserDefaults.standard.string(forKey: Preferences.readingSettings) ?? Preferences.readingSettingsDefault
        return StyleID(rawValue: Preferences.decodeReadingSettings(json).style)
    }

    /// The text of a user style's file; nil for built-in styles and for a file that cannot be read.
    nonisolated static func userCSS(for style: StyleID) -> String? {
        guard let name = style.userFileName else { return nil }
        return try? String(contentsOf: folderURL.appendingPathComponent(name), encoding: .utf8)
    }

    // MARK: - Previews

    /// A preview to reload when the style it shows is saved. Held weakly. Starts watching the folder.
    func register(_ preview: PreviewController) {
        previews.add(preview)
        startWatching()
    }

    // MARK: - Folder

    /// Makes the folder if needed and shows it in the Finder.
    func openFolder() {
        do {
            try FileManager.default.createDirectory(at: Self.folderURL, withIntermediateDirectories: true)
        } catch {
            NSSound.beep()
            NSLog("Diptych: could not create the Styles folder: \(error.localizedDescription)")
            return
        }
        startWatching()
        NSWorkspace.shared.open(Self.folderURL)
    }

    /// The sample styles bundled with the app (`Contents/Resources/sample-styles`, PLAN.md §11.4).
    nonisolated static let samplesURL: URL? = Bundle.main.resourceURL?.appendingPathComponent("sample-styles", isDirectory: true)

    /// Copies bundled sample styles into the Styles folder (making it if need be): each sample once, never over
    /// an existing file, and never again after the user deletes it. Remembered in `Preferences.offeredSampleStyles`.
    static func installSampleStyles(defaults: UserDefaults = .standard, fileManager: FileManager = .default) {
        guard let samplesURL, let available = try? fileManager.contentsOfDirectory(atPath: samplesURL.path) else { return }
        let offered = Set(defaults.stringArray(forKey: Preferences.offeredSampleStyles) ?? [])
        let existing = (try? fileManager.contentsOfDirectory(atPath: folderURL.path)) ?? []
        let toInstall = StyleCatalog.samplesToInstall(available: available, alreadyOffered: offered, existing: existing)
        var nowOffered = offered
        for name in available where StyleCatalog.isUserStyleFileName(name) && !toInstall.contains(name) {
            nowOffered.insert(name)   // already in the folder (or offered): counts as offered
        }
        if !toInstall.isEmpty {
            do {
                try fileManager.createDirectory(at: folderURL, withIntermediateDirectories: true)
            } catch {
                NSLog("Diptych: could not create the Styles folder: \(error.localizedDescription)")
                return
            }
        }
        for name in toInstall {
            do {
                try fileManager.copyItem(at: samplesURL.appendingPathComponent(name), to: folderURL.appendingPathComponent(name))
                nowOffered.insert(name)
            } catch {
                NSLog("Diptych: could not copy the sample style \(name): \(error.localizedDescription)")
            }
        }
        if nowOffered != offered { defaults.set(nowOffered.sorted(), forKey: Preferences.offeredSampleStyles) }
    }

    /// Watches the folder if it exists and is not watched yet, and rescans it. Safe to call often. The first
    /// call also installs any sample styles not offered before.
    func startWatching() {
        if !samplesChecked {
            samplesChecked = true
            Self.installSampleStyles()
        }
        if folderSource == nil { armFolderSource() }
        refresh()
    }

    private func armFolderSource() {
        folderSource?.cancel()
        folderSource = nil
        let fd = open(Self.folderURL.path, O_EVTONLY)
        guard fd >= 0 else { return }   // no folder yet: watched once "Open Styles Folder…" makes it
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let event = self.folderSource?.data ?? []
                // The folder itself was moved or deleted: stop following it; a later call re-arms.
                if !event.isDisjoint(with: [.delete, .rename, .revoke]) {
                    self.folderSource?.cancel()
                    self.folderSource = nil
                }
                self.scheduleRefresh()
            }
        }
        source.setCancelHandler { close(fd) }
        folderSource = source
        source.resume()
    }

    /// Editors write several events per save: wait until they settle.
    private func scheduleRefresh() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            self.refresh()
        }
    }

    /// Rescans the folder: updates the list, the per-file watchers, and reloads styles that changed.
    func refresh() {
        let styles = StyleCatalog.userStyles(in: Self.folderURL)
        let names = styles.compactMap(\.userFileName)
        var dates: [String: Date] = [:]
        for name in names {
            let url = Self.folderURL.appendingPathComponent(name).resolvingSymlinksInPath()
            dates[name] = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        }

        var changed: Set<String> = []
        if hasScanned {
            for (name, date) in dates where modificationDates[name] != date { changed.insert(name) }
            for name in modificationDates.keys where dates[name] == nil { changed.insert(name) }
        }
        hasScanned = true
        modificationDates = dates

        for name in fileWatchers.keys where dates[name] == nil {
            fileWatchers.removeValue(forKey: name)?.stop()
        }
        for name in names where fileWatchers[name] == nil {
            let watcher = FileWatcher()
            watcher.onChange = { [weak self] in self?.refresh() }
            watcher.watch(Self.folderURL.appendingPathComponent(name))
            fileWatchers[name] = watcher
        }

        if styles != userStyles { userStyles = styles }
        if !changed.isEmpty { reloadPreviews(using: changed) }
    }

    private func reloadPreviews(using fileNames: Set<String>) {
        for preview in previews.allObjects {
            if let name = StyleID(rawValue: preview.readingSettings.style).userFileName, fileNames.contains(name) {
                preview.reloadUserStyle()
            }
        }
    }
}
