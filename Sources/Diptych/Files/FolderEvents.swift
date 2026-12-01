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
    final class Subscription {
        fileprivate var onCancel: (@MainActor () -> Void)?
        @MainActor func cancel() { onCancel?(); onCancel = nil }
        // deinit must also unsubscribe (hop to the main actor if needed).
    }

    static let shared = FolderEvents()

    /// Calls `handler` on the main actor for each batch of changes under `root`.
    func subscribe(root: URL, handler: @escaping @MainActor (Change) -> Void) -> Subscription {
        fatalError("FolderEvents.subscribe: implemented by the FSEvents workstream (PLAN.md §12.4)")
    }
}
