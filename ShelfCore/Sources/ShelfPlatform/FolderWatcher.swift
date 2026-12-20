import CoreServices
import Darwin
import Dispatch
import Foundation

/// One path FSEvents reported as changed.
///
/// `path` is only ever a hint to re-stat. An atomic save emits an event for a
/// temporary path that no longer exists alongside the real one, so nothing here may
/// be treated as a file that can be opened.
public struct FolderChange: Sendable, Hashable {
    public let path: String
    /// The canonical watch root containing `path`, when it is inside one.
    public let root: String?
    public let isDirectory: Bool
    public let isFile: Bool
    /// FSEvents lost detail; the subtree below `path` has to be walked.
    public let mustRescanSubtree: Bool

    public init(path: String, root: String?, isDirectory: Bool, isFile: Bool, mustRescanSubtree: Bool) {
        self.path = path
        self.root = root
        self.isDirectory = isDirectory
        self.isFile = isFile
        self.mustRescanSubtree = mustRescanSubtree
    }
}

/// A coalesced burst of changes. One Live save produces several FSEvents events and
/// arrives here as a single batch.
public struct FolderChangeBatch: Sendable, Hashable {
    public let changes: [FolderChange]
    /// Events were dropped, a watch root moved, or a volume came or went: rescan everything.
    public let requiresFullRescan: Bool
    /// Replay of events recorded while Shelf was not running has finished.
    public let historyComplete: Bool
    public let lastEventID: UInt64

    public init(
        changes: [FolderChange],
        requiresFullRescan: Bool,
        historyComplete: Bool,
        lastEventID: UInt64
    ) {
        self.changes = changes
        self.requiresFullRescan = requiresFullRescan
        self.historyComplete = historyComplete
        self.lastEventID = lastEventID
    }

    /// The canonical watch roots touched by this batch, which is what a caller rescans.
    public var affectedRoots: Set<String> {
        Set(changes.compactMap(\.root))
    }
}

/// Everything needed to resume where the last run stopped.
///
/// The event id alone is meaningless if the volume changed, so it is paired with the
/// per-root volume UUID.
public struct FolderWatchResumeToken: Sendable, Hashable, Codable {
    public let eventID: UInt64
    public let volumeUUIDs: [String: String]

    public init(eventID: UInt64, volumeUUIDs: [String: String]) {
        self.eventID = eventID
        self.volumeUUIDs = volumeUUIDs
    }
}

public enum FolderWatchResumption: Sendable, Hashable {
    /// Events recorded since the token are being replayed; a `historyComplete` batch ends them.
    case replayingHistory
    /// No usable token, so the caller must do a full rescan itself.
    case fullRescanRequired
}

public enum FolderWatcherError: Error, Sendable, Equatable {
    case noRoots
    case alreadyRunning
    case streamCreationFailed
}

/// Watches every library folder with a single FSEvents stream delivered on a private
/// dispatch queue.
public final class FolderWatcher: Sendable {
    /// Coalesced batches. Safe to start iterating before `start()`.
    public let changes: AsyncStream<FolderChangeBatch>

    public let roots: [URL]
    /// Fully resolved watch roots. FSEvents reports resolved paths (`/private/tmp`, not
    /// `/tmp`), so anything compared against an event path must use these.
    public let canonicalRoots: [String]

    private let state: FolderWatcherState

    public init(
        roots: [URL],
        latency: TimeInterval = 1.5,
        coalescingWindow: TimeInterval = 0.3,
        label: String = "com.shelf.folder-watcher"
    ) {
        self.roots = roots
        let canonical = Self.canonicalise(roots)
        canonicalRoots = canonical

        let queue = DispatchQueue(label: label, qos: .utility)

        var escapedContinuation: AsyncStream<FolderChangeBatch>.Continuation!
        changes = AsyncStream(bufferingPolicy: .unbounded) { escapedContinuation = $0 }

        state = FolderWatcherState(
            canonicalRoots: canonical,
            latency: latency,
            coalescingWindow: coalescingWindow,
            queue: queue,
            continuation: escapedContinuation
        )
    }

    deinit {
        state.stop()
        state.finish()
    }

    @discardableResult
    public func start(resuming token: FolderWatchResumeToken? = nil) throws -> FolderWatchResumption {
        guard !canonicalRoots.isEmpty else { throw FolderWatcherError.noRoots }
        return try state.start(resuming: token)
    }

    /// Tears the stream down. `start()` may be called again afterwards.
    public func stop() {
        state.stop()
    }

    /// Stops watching and closes `changes`, so a consumer's `for await` loop ends.
    /// Terminal: the watcher cannot usefully be restarted after this.
    public func finish() {
        state.stop()
        state.finish()
    }

    public var isRunning: Bool { state.isRunning }

    /// Forces FSEvents to deliver anything buffered, then delivers the coalesced batch.
    /// Intended for tests and for a clean shutdown.
    public func flush() {
        state.flushSync()
    }

    /// A token for the next launch. Call it at quit.
    public func resumeToken() -> FolderWatchResumeToken {
        FolderWatchResumeToken(
            eventID: FSEventsGetCurrentEventId(),
            volumeUUIDs: Self.volumeUUIDs(for: canonicalRoots)
        )
    }

    static func canonicalise(_ roots: [URL]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for root in roots {
            let path = CanonicalPath.resolve(root)
            if seen.insert(path).inserted { result.append(path) }
        }
        return result
    }

    static func volumeUUIDs(for canonicalRoots: [String]) -> [String: String] {
        var uuids: [String: String] = [:]
        for root in canonicalRoots {
            var status = stat()
            guard stat(root, &status) == 0 else { continue }
            guard let uuid = FSEventsCopyUUIDForDevice(status.st_dev) else { continue }
            uuids[root] = CFUUIDCreateString(nil, uuid) as String
        }
        return uuids
    }

    static func root(containing path: String, in canonicalRoots: [String]) -> String? {
        canonicalRoots.first { root in
            path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
    }
}

// MARK: - Mutable state

/// Holds everything the C callback touches. All mutation happens on `queue`, which is
/// serial, except `start`/`stop` which take the lock.
final class FolderWatcherState: @unchecked Sendable {
    private let lock = NSLock()
    private let queue: DispatchQueue
    private let continuation: AsyncStream<FolderChangeBatch>.Continuation

    let canonicalRoots: [String]
    let latency: TimeInterval
    let coalescingWindow: TimeInterval

    private var stream: FSEventStreamRef?
    private var finished = false

    private var pending: [String: FolderChange] = [:]
    private var pendingFullRescan = false
    private var pendingHistoryComplete = false
    private var pendingLastEventID: UInt64 = 0
    private var flushScheduled = false

    init(
        canonicalRoots: [String],
        latency: TimeInterval,
        coalescingWindow: TimeInterval,
        queue: DispatchQueue,
        continuation: AsyncStream<FolderChangeBatch>.Continuation
    ) {
        self.canonicalRoots = canonicalRoots
        self.latency = latency
        self.coalescingWindow = coalescingWindow
        self.queue = queue
        self.continuation = continuation
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stream != nil
    }

    func start(resuming token: FolderWatchResumeToken?) throws -> FolderWatchResumption {
        lock.lock()
        defer { lock.unlock() }
        guard stream == nil else { throw FolderWatcherError.alreadyRunning }

        let resumption = Self.resumption(for: token, canonicalRoots: canonicalRoots)
        let sinceWhen: FSEventStreamEventId = switch resumption {
        case .replayingHistory: token?.eventID ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
        case .fullRescanRequired: FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
        }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagWatchRoot
                | kFSEventStreamCreateFlagIgnoreSelf
        )

        guard
            let created = FSEventStreamCreate(
                kCFAllocatorDefault,
                shelfFolderWatcherCallback,
                &context,
                canonicalRoots as CFArray,
                sinceWhen,
                latency,
                flags
            )
        else { throw FolderWatcherError.streamCreationFailed }

        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamSetDispatchQueue(created, nil)
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            throw FolderWatcherError.streamCreationFailed
        }

        stream = created
        return resumption
    }

    func stop() {
        lock.lock()
        let toTearDown = stream
        stream = nil
        lock.unlock()

        guard let toTearDown else { return }
        FSEventStreamStop(toTearDown)
        FSEventStreamSetDispatchQueue(toTearDown, nil)
        FSEventStreamInvalidate(toTearDown)
        FSEventStreamRelease(toTearDown)
    }

    func finish() {
        lock.lock()
        let alreadyFinished = finished
        finished = true
        lock.unlock()
        guard !alreadyFinished else { return }
        continuation.finish()
    }

    func flushSync() {
        lock.lock()
        let current = stream
        lock.unlock()
        if let current { FSEventStreamFlushSync(current) }
        queue.sync { self.emitPending() }
    }

    static func resumption(
        for token: FolderWatchResumeToken?,
        canonicalRoots: [String]
    ) -> FolderWatchResumption {
        guard let token, token.eventID != 0 else { return .fullRescanRequired }
        let current = FolderWatcher.volumeUUIDs(for: canonicalRoots)
        for root in canonicalRoots {
            guard let now = current[root], let then = token.volumeUUIDs[root], now == then else {
                return .fullRescanRequired
            }
        }
        return .replayingHistory
    }

    // Called on `queue` by the C callback only.
    func ingest(paths: [String], flags: [FSEventStreamEventFlags], ids: [FSEventStreamEventId]) {
        for index in paths.indices {
            let flag = index < flags.count ? flags[index] : 0
            let eventID = index < ids.count ? ids[index] : 0
            pendingLastEventID = max(pendingLastEventID, eventID)

            if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 {
                pendingHistoryComplete = true
                continue
            }
            if flag & FSEventStreamEventFlags(
                kFSEventStreamEventFlagUserDropped
                    | kFSEventStreamEventFlagKernelDropped
                    | kFSEventStreamEventFlagEventIdsWrapped
                    | kFSEventStreamEventFlagRootChanged
                    | kFSEventStreamEventFlagMount
                    | kFSEventStreamEventFlagUnmount
            ) != 0 {
                pendingFullRescan = true
            }

            let path = paths[index]
            let change = FolderChange(
                path: path,
                root: FolderWatcher.root(containing: path, in: canonicalRoots),
                isDirectory: flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0,
                isFile: flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0,
                mustRescanSubtree: flag
                    & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0
            )
            if let existing = pending[path] {
                pending[path] = FolderChange(
                    path: path,
                    root: existing.root ?? change.root,
                    isDirectory: existing.isDirectory || change.isDirectory,
                    isFile: existing.isFile || change.isFile,
                    mustRescanSubtree: existing.mustRescanSubtree || change.mustRescanSubtree
                )
            } else {
                pending[path] = change
            }
        }

        scheduleFlush()
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        guard coalescingWindow > 0 else {
            emitPending()
            return
        }
        flushScheduled = true
        queue.asyncAfter(deadline: .now() + coalescingWindow) { [weak self] in
            self?.emitPending()
        }
    }

    private func emitPending() {
        flushScheduled = false
        guard !pending.isEmpty || pendingFullRescan || pendingHistoryComplete else { return }

        let batch = FolderChangeBatch(
            changes: pending.values.sorted { $0.path < $1.path },
            requiresFullRescan: pendingFullRescan,
            historyComplete: pendingHistoryComplete,
            lastEventID: pendingLastEventID
        )
        pending.removeAll(keepingCapacity: true)
        pendingFullRescan = false
        pendingHistoryComplete = false

        lock.lock()
        let isFinished = finished
        lock.unlock()
        guard !isFinished else { return }
        continuation.yield(batch)
    }
}

// MARK: - C callback

/// A C callback written as a closure inside top-level code inherits `@MainActor`
/// under Swift 6 and traps in `_dispatch_assert_queue_fail` on the first event.
/// It has to be a file-scope `nonisolated func`, with state carried through `info`.
private nonisolated func shelfFolderWatcherCallback(
    streamRef: ConstFSEventStreamRef,
    clientCallBackInfo: UnsafeMutableRawPointer?,
    numEvents: Int,
    eventPaths: UnsafeMutableRawPointer,
    eventFlags: UnsafePointer<FSEventStreamEventFlags>,
    eventIds: UnsafePointer<FSEventStreamEventId>
) {
    guard let clientCallBackInfo, numEvents > 0 else { return }
    let state = Unmanaged<FolderWatcherState>.fromOpaque(clientCallBackInfo).takeUnretainedValue()

    // kFSEventStreamCreateFlagUseCFTypes makes this a CFArray of CFString.
    let cfPaths = unsafeBitCast(eventPaths, to: CFArray.self)
    guard let paths = cfPaths as? [String], paths.count == numEvents else { return }

    let flags = Array(UnsafeBufferPointer(start: eventFlags, count: numEvents))
    let ids = Array(UnsafeBufferPointer(start: eventIds, count: numEvents))

    state.ingest(paths: paths, flags: flags, ids: ids)
}
