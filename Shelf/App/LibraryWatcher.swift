import Foundation
import ShelfPlatform

/// Turns FSEvents batches into "re-stat these project folders".
///
/// Two traps recorded in DESIGN.md §4.1 shape this file:
/// paths are compared with `CanonicalPath.resolve`, never `URL.resolvingSymlinksInPath()`,
/// because Foundation resolves the link and strips `/private` again so no event path ever
/// matches; and an event path is only ever a hint to re-stat, never a file to open, because an
/// atomic save in Live emits events for temp paths that are already gone by the time we look.
@MainActor
final class LibraryWatcher {
    struct Callbacks {
        /// Canonical project folder paths that need re-indexing.
        var projectsChanged: @MainActor ([String]) -> Void
        /// Something happened that per-project refreshes cannot cover.
        var fullRescanNeeded: @MainActor () -> Void
    }

    private let debounce: Duration
    private var watcher: FolderWatcher?
    private var consumeTask: Task<Void, Never>?
    private var flushTask: Task<Void, Never>?
    /// Internal, like `ingest`, so a test can install callbacks and deliver the batches one
    /// export produces. `kFSEventStreamCreateFlagIgnoreSelf` means a test that writes the files
    /// itself receives no events at all (DESIGN.md 4.1), so there is nothing to observe
    /// otherwise.
    var callbacks: Callbacks?

    private var knownProjectFolders: [String] = []
    private var pendingProjectFolders: Set<String> = []
    private var pendingFullRescan = false

    private(set) var isWatching = false

    init(debounce: Duration = .seconds(2)) {
        self.debounce = debounce
    }

    /// Canonical forms of every indexed project folder, longest first so the deepest nested
    /// project wins when projects are nested (DESIGN.md §4.1).
    func setProjectFolders(_ paths: [String]) {
        knownProjectFolders = paths
            .map { CanonicalPath.resolve($0) ?? $0 }
            .sorted { $0.count > $1.count }
    }

    @discardableResult
    func start(
        roots: [URL],
        resuming token: FolderWatchResumeToken?,
        callbacks: Callbacks
    ) throws -> FolderWatchResumption? {
        stop()
        guard !roots.isEmpty else { return nil }

        self.callbacks = callbacks
        let watcher = FolderWatcher(roots: roots)
        self.watcher = watcher

        consumeTask = Task { @MainActor [weak self] in
            for await batch in watcher.changes {
                guard let self else { return }
                self.ingest(batch)
            }
        }

        do {
            let resumption = try watcher.start(resuming: token)
            isWatching = true
            return resumption
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        flushTask?.cancel()
        flushTask = nil
        consumeTask?.cancel()
        consumeTask = nil
        watcher?.finish()
        watcher = nil
        callbacks = nil
        pendingProjectFolders.removeAll()
        pendingFullRescan = false
        isWatching = false
    }

    /// A token to hand back to `start(resuming:)` next launch, so edits made while Shelf was
    /// not running are replayed instead of forcing a cold scan.
    func resumeToken() -> FolderWatchResumeToken? {
        watcher?.resumeToken()
    }

    func ingest(_ batch: FolderChangeBatch) {
        if batch.requiresFullRescan {
            pendingFullRescan = true
        }

        for change in batch.changes {
            guard change.root != nil else { continue }
            if let folder = Self.projectFolder(containing: change.path, in: knownProjectFolders) {
                pendingProjectFolders.insert(folder)
            } else if change.mustRescanSubtree || Self.looksLikeSet(change.path) {
                // A set appeared somewhere no indexed project covers: a new project folder.
                pendingFullRescan = true
            }
        }

        scheduleFlush()
    }

    private func scheduleFlush() {
        guard !pendingProjectFolders.isEmpty || pendingFullRescan else { return }
        guard flushTask == nil else { return }
        flushTask = Task { @MainActor [weak self, debounce] in
            try? await Task.sleep(for: debounce)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    private func flush() {
        flushTask = nil
        let folders = pendingProjectFolders.sorted()
        let needsFullRescan = pendingFullRescan
        pendingProjectFolders.removeAll()
        pendingFullRescan = false

        guard let callbacks else { return }
        if needsFullRescan {
            callbacks.fullRescanNeeded()
        } else if !folders.isEmpty {
            callbacks.projectsChanged(folders)
        }
    }

    /// `folders` must be sorted longest-first.
    nonisolated static func projectFolder(containing path: String, in folders: [String]) -> String? {
        folders.first { folder in
            path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
        }
    }

    private nonisolated static func looksLikeSet(_ path: String) -> Bool {
        (path as NSString).pathExtension.lowercased() == "als"
    }
}
