import Foundation

/// Calls `onChange` (on the main actor, debounced) when the file at a path is modified, replaced
/// (atomic saves swap the inode), deleted or moved away.
///
/// A `DispatchSource` watches one open file descriptor, which follows the *inode*. After any event the
/// watcher closes it and re-opens the *path*, retrying for a couple of seconds if the path is briefly
/// absent (editors that save by write-temp-then-rename). If the file stays gone the watcher stays quiet
/// and the window keeps showing what it has.
@MainActor
final class FileWatcher {
    var onChange: (@MainActor () -> Void)?

    private var url: URL?
    private var source: DispatchSourceFileSystemObject?
    private var debounce: Task<Void, Never>?
    private var generation = 0

    /// Starts watching `url` (or stops, when nil). Watching the same URL again is a no-op.
    func watch(_ newURL: URL?) {
        guard newURL != url || (newURL != nil && source == nil) else { return }
        stop()
        url = newURL
        if newURL != nil { arm(retries: 6) }
    }

    func stop() {
        generation += 1
        debounce?.cancel()
        debounce = nil
        source?.cancel()
        source = nil
        url = nil
    }

    isolated deinit {
        source?.cancel()
        debounce?.cancel()
    }

    private func arm(retries: Int) {
        source?.cancel()
        source = nil
        guard let url else { return }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else {
            // Path momentarily missing (atomic replace in progress, or really gone): retry a few times.
            guard retries > 0 else { return }
            let gen = generation
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, self.generation == gen else { return }
                self.arm(retries: retries - 1)
                // If the file reappeared, report it: it may have been replaced.
                if self.source != nil { self.scheduleNotification() }
            }
            return
        }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename, .revoke], queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let event = self.source?.data ?? []
                // The inode was replaced or unlinked: follow the path to the new file.
                if !event.isDisjoint(with: [.delete, .rename, .revoke]) { self.arm(retries: 6) }
                self.scheduleNotification()
            }
        }
        src.setCancelHandler { close(fd) }
        source = src
        src.resume()
    }

    /// Writers often produce several events per save; wait until they settle.
    private func scheduleNotification() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.onChange?()
        }
    }
}
