import Dispatch
import Foundation
import ShelfCore

/// The part of a probe that has to touch the folder or ask the volume a question — the part that
/// can block. Separated so it can be run behind a timeout, and faked in a test.
public struct DestinationFolderFacts: Sendable, Equatable {
    public var folderExists: Bool
    public var isDirectory: Bool
    public var isWritable: Bool
    public var volumeName: String?
    public var volumeIsRemovable: Bool
    public var volumeIsLocal: Bool
    public var totalCapacityBytes: Int64?
    public var availableCapacityBytes: Int64?

    public init(
        folderExists: Bool = false,
        isDirectory: Bool = false,
        isWritable: Bool = false,
        volumeName: String? = nil,
        volumeIsRemovable: Bool = false,
        volumeIsLocal: Bool = false,
        totalCapacityBytes: Int64? = nil,
        availableCapacityBytes: Int64? = nil
    ) {
        self.folderExists = folderExists
        self.isDirectory = isDirectory
        self.isWritable = isWritable
        self.volumeName = volumeName
        self.volumeIsRemovable = volumeIsRemovable
        self.volumeIsLocal = volumeIsLocal
        self.totalCapacityBytes = totalCapacityBytes
        self.availableCapacityBytes = availableCapacityBytes
    }
}

/// Gathers the facts about a destination folder for `DestinationStatusRules` to judge
/// (DESIGN.md §3.3, GitHub #19).
///
/// Two rules, and a dead network mount is the reason for both:
///
/// 1. **The mount table first, and on its own.** `FileManager.mountedVolumeURLs` with no resource
///    keys is answered from the kernel's list of mounts and never walks to a server, so a
///    destination on an unplugged drive or an unmounted share is settled without going near the
///    path. Prefetching capacity on that call would ask *every* mounted volume, including the hung
///    one this pass exists to avoid.
/// 2. **Everything after that behind a timeout.** `stat` on a dead mount blocks for the better part
///    of a minute, and the destination cards refresh from the UI.
///
/// Probing is read-only (principle 1): nothing here creates, opens for writing, or removes
/// anything. Writability is answered by asking the file system, not by writing a file.
public struct DestinationProber: Sendable {
    /// The mount table.
    ///
    /// It takes the resource keys the caller wants prefetched, which looks redundant for a source
    /// that is only ever asked for none — and that is the point: it lets a test assert that this
    /// pass requests no keys, which is the difference between a probe that survives an unreachable
    /// share and one that hangs on it.
    public typealias VolumeSource = @Sendable (_ prefetching: [URLResourceKey]?) -> [URL]

    /// The blocking half. `volume` is the mount point the path resolved to, so capacity is asked of
    /// that one volume rather than of all of them.
    public typealias Inspector = @Sendable (_ folder: URL, _ volume: URL) -> DestinationFolderFacts

    /// Long enough for a sleeping drive to spin up, short enough that a card does not look stuck.
    public static let defaultTimeout: TimeInterval = 3

    public let timeout: TimeInterval
    private let volumes: VolumeSource
    private let inspect: Inspector

    public init(
        timeout: TimeInterval = DestinationProber.defaultTimeout,
        volumes: @escaping VolumeSource = DestinationProber.mountedVolumes,
        inspect: @escaping Inspector = DestinationProber.inspectFolder
    ) {
        self.timeout = timeout
        self.volumes = volumes
        self.inspect = inspect
    }

    /// Never throws and never blocks past `timeout`: an unreachable destination is a state, not an
    /// error (DESIGN.md §3.3).
    public func probe(path: String, now: Date = Date()) async -> DestinationProbe {
        let mountedPaths = volumes(nil).map { $0.path(percentEncoded: false) }
        guard let volumePath = DestinationStatusRules.enclosingVolumePath(
            forPath: path,
            mountedVolumePaths: mountedPaths)
        else {
            return .unmounted(path: path, probedAt: now)
        }

        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let volume = URL(fileURLWithPath: volumePath, isDirectory: true)
        let inspect = self.inspect
        guard let facts = await Self.gather(timeout: timeout, { inspect(folder, volume) }) else {
            return .unresponsive(path: path, volumePath: volumePath, probedAt: now)
        }

        return DestinationProbe(
            path: path,
            folderExists: facts.folderExists,
            isDirectory: facts.isDirectory,
            isWritable: facts.isWritable,
            volumeIsMounted: true,
            volumePath: volumePath,
            volumeName: facts.volumeName,
            volumeIsRemovable: facts.volumeIsRemovable,
            volumeIsLocal: facts.volumeIsLocal,
            totalCapacityBytes: facts.totalCapacityBytes,
            availableCapacityBytes: facts.availableCapacityBytes,
            probedAt: now)
    }

    // MARK: - The real file system

    public static let mountedVolumes: VolumeSource = { keys in
        FileManager().mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) ?? []
    }

    public static let inspectFolder: Inspector = { folder, volume in
        // Declared inside the closure: a `@Sendable` closure may not mutate a captured `var`.
        var facts = DestinationFolderFacts()
        let fileManager = FileManager()
        let path = folder.path(percentEncoded: false)

        var isDirectory: ObjCBool = false
        facts.folderExists = fileManager.fileExists(atPath: path, isDirectory: &isDirectory)
        facts.isDirectory = facts.folderExists && isDirectory.boolValue
        // `access(2)` under the hood, which is read-only and already answers `false` on a read-only
        // mount — so `.readOnly` needs no trial write inside the user's folder (principle 1).
        facts.isWritable = facts.isDirectory && fileManager.isWritableFile(atPath: path)

        if let values = try? volume.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeIsRemovableKey,
            .volumeIsLocalKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]) {
            facts.volumeName = values.volumeName
            facts.volumeIsRemovable = values.volumeIsRemovable ?? false
            facts.volumeIsLocal = values.volumeIsLocal ?? false
            facts.totalCapacityBytes = values.volumeTotalCapacity.map(Int64.init)
            // "For important usage" is the figure the Finder shows: it counts space that can be
            // reclaimed by purging caches and local snapshots, which is the honest answer to "will
            // this archive fit". Not every file system reports it — a network share usually does
            // not — hence the plain free-space fallback.
            facts.availableCapacityBytes = values.volumeAvailableCapacityForImportantUsage
                ?? values.volumeAvailableCapacity.map(Int64.init)
        }
        return facts
    }

    // MARK: - Giving up on a hung mount

    /// Runs `work` on its own thread and returns `nil` if it has not finished by `timeout`.
    ///
    /// Not a `TaskGroup` racing a `Task.sleep`: `withTaskGroup` does not return until every child
    /// task has finished, so a child blocked in `stat(2)` would hold the caller for exactly as long
    /// as the hang the timeout exists to escape. A one-shot resume lets the caller walk away at the
    /// deadline and leaves the stuck thread to finish in its own time — one parked thread per
    /// unreachable destination, which is the price of a file system API with no cancellable `stat`.
    ///
    /// **A dedicated thread, and a deadline that cannot queue behind it** (GitHub #62). Both used
    /// to go to `DispatchQueue.global(qos: .utility)`, which made the timeout worthless in the one
    /// situation it exists for: when that pool is saturated, the work is not scheduled *and
    /// neither is the deadline meant to rescue it*. CI demonstrated the result — a probe of a
    /// local, present, writable temp folder reported `timedOut` after **278 seconds** against a
    /// 60-second timeout, because both items sat unscheduled behind a busy pool. The shipping
    /// 3-second default guaranteed nothing, and the visible effect is a healthy drive reading as
    /// *disconnected* on Backups & health.
    ///
    /// A `Thread` is not drawn from a pool, so the work starts immediately however loaded the Mac
    /// is; the deadline goes on a `DispatchSourceTimer` of its own so it fires on time regardless
    /// of what the work is doing. Costly per probe, which is fine: a destination is probed once
    /// per screen refresh, not per frame.
    private static func gather<T: Sendable>(
        timeout: TimeInterval,
        _ work: @escaping @Sendable () -> T
    ) async -> T? {
        let gate = OneShot<T>()
        return await withCheckedContinuation { continuation in
            // Attached before either side starts, so `finish` can never arrive before there is
            // something to resume.
            gate.attach(continuation)

            let deadline = DispatchSource.makeTimerSource(
                queue: DispatchQueue(label: "shelf.destination-probe.deadline", qos: .userInitiated))
            deadline.schedule(deadline: .now() + max(0, timeout))
            deadline.setEventHandler {
                gate.finish(nil)
                deadline.cancel()
            }
            // Held by the handler's own closure until it fires or the work cancels it; a timer
            // source that goes out of scope stops.
            deadline.activate()

            let thread = Thread {
                let value = work()
                // Cancel first: the gate is one-shot, so the only thing left to do is stop the
                // timer from keeping a thread alive for a probe that has already answered.
                deadline.cancel()
                gate.finish(value)
            }
            thread.name = "shelf.destination-probe"
            thread.qualityOfService = .userInitiated
            // The default stack, deliberately. Shrinking it looked like a cheap saving for a
            // thread that only calls `stat` — but these go through Foundation and CoreFoundation,
            // which need far more than a token stack, and the thread died without ever resuming
            // the continuation. A parked thread's stack is virtual anyway: untouched pages cost
            // address space, not memory.
            thread.start()
        }
    }
}

/// A continuation either the work or the deadline may resume, whichever lands first. Resuming a
/// continuation twice is a crash, so the lock is the whole of this type's job.
private final class OneShot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?

    func attach(_ continuation: CheckedContinuation<T?, Never>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func finish(_ value: T?) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
    }
}
