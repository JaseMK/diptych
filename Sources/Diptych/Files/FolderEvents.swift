import CoreServices
import Foundation

/// File-system change notices for a Files sidebar root (PLAN.md §12.4): one FSEvents stream per root,
/// shared by every subscriber to that root and stopped when the last subscription goes.
///
/// - Stream: `kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot`, latency 0.3 s, no
///   file-level events, delivered on the main queue.
/// - Each event path is a folder whose contents changed. Paths are reported resolved and standardized
///   (`URL(fileURLWithPath:).resolvingSymlinksInPath().standardizedFileURL.path`), with no trailing slash.
/// - `everything` is set when FSEvents says sub-folders must be rescanned (dropped events, `MustScanSubDirs`,
///   `UserDropped`, `KernelDropped`, `EventIdsWrapped`) or the root itself changed (`RootChanged`, i.e.
///   the root was moved or deleted).
@MainActor
final class FolderEvents {
    struct Change: Equatable {
        /// Resolved, standardized paths of folders whose contents changed.
        var folders: Set<String>
        /// Re-list everything that's loaded, and check the root still exists.
        var everything: Bool
    }

    /// Keep it alive to keep receiving; `cancel()` or releasing it unsubscribes.
    @MainActor
    final class Subscription {
        fileprivate var onCancel: (@MainActor () -> Void)?

        func cancel() {
            let action = onCancel
            onCancel = nil
            action?()
        }

        isolated deinit { cancel() }
    }

    static let shared = FolderEvents()

    /// Calls `handler` on the main actor for each batch of changes under `root`.
    func subscribe(root: URL, handler: @escaping @MainActor (Change) -> Void) -> Subscription {
        let key = Self.normalize(root.path)
        let stream: SharedStream
        if let existing = streams[key] {
            stream = existing
        } else {
            stream = SharedStream(path: key)
            streams[key] = stream
        }
        let id = UUID()
        stream.handlers[id] = handler

        let subscription = Subscription()
        subscription.onCancel = { [weak self, weak stream] in
            guard let self, let stream else { return }
            stream.handlers[id] = nil
            if stream.handlers.isEmpty {
                stream.stop()
                // Only drop the entry if it is still this stream.
                if self.streams[key] === stream { self.streams[key] = nil }
            }
        }
        return subscription
    }

    // MARK: - Streams

    private var streams: [String: SharedStream] = [:]

    /// Resolved, standardized path without a trailing slash (except "/").
    nonisolated static func normalize(_ path: String) -> String {
        var p = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        // Foundation drops "/private" for /var, /tmp and /etc only while the path exists; FSEvents reports
        // a deleted root with the real spelling, so do the same here to keep the spelling stable.
        for prefix in ["/private/var", "/private/tmp", "/private/etc"]
        where p == prefix || p.hasPrefix(prefix + "/") {
            p.removeFirst("/private".count)
            break
        }
        return p
    }

    /// Lets the C callback get back to the stream without retaining it (the stream's lifetime is
    /// managed by `FolderEvents`). The stream context retains the box; releasing the FSEventStream
    /// releases the box.
    private final class Box {
        weak var stream: SharedStream?
        init(_ stream: SharedStream) { self.stream = stream }
    }

    @MainActor
    private final class SharedStream {
        var handlers: [UUID: @MainActor (Change) -> Void] = [:]
        private var ref: FSEventStreamRef?

        init(path: String) {
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passRetained(Box(self)).toOpaque(),
                retain: nil,
                release: { info in
                    if let info { Unmanaged<Box>.fromOpaque(info).release() }
                },
                copyDescription: nil)
            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
                    | kFSEventStreamCreateFlagUseCFTypes)
            let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
                guard let info else { return }
                let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
                let paths = (Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String]) ?? []
                let flagValues = Array(UnsafeBufferPointer(start: eventFlags, count: count))
                MainActor.assumeIsolated {
                    box.stream?.deliver(paths: paths, flags: flagValues)
                }
            }
            guard let created = FSEventStreamCreate(
                kCFAllocatorDefault, callback, &context, [path] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags)
            else {
                // The context was not adopted: balance the retain above.
                if let info = context.info { Unmanaged<Box>.fromOpaque(info).release() }
                return
            }
            FSEventStreamSetDispatchQueue(created, .main)
            if FSEventStreamStart(created) {
                ref = created
            } else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
            }
        }

        func stop() {
            guard let ref else { return }
            self.ref = nil
            FSEventStreamStop(ref)
            FSEventStreamInvalidate(ref)
            FSEventStreamRelease(ref)
        }

        isolated deinit { stop() }

        func deliver(paths: [String], flags: [FSEventStreamEventFlags]) {
            guard !paths.isEmpty else { return }
            let everythingMask = FSEventStreamEventFlags(
                kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
                    | kFSEventStreamEventFlagRootChanged)
            var change = Change(folders: [], everything: false)
            for (i, path) in paths.enumerated() {
                change.folders.insert(FolderEvents.normalize(path))
                if i < flags.count, flags[i] & everythingMask != 0 { change.everything = true }
            }
            // A handler may cancel subscriptions (its own or others'): iterate over a snapshot and
            // skip any that went away meanwhile.
            for id in Array(handlers.keys) {
                handlers[id]?(change)
            }
        }
    }
}
