import Foundation

public enum DestinationLockError: Error, Equatable, Sendable {
    /// Another run holds the destination. The holder travels with the error so the UI can say
    /// *which* run ("backing up, since 14:02") instead of "busy".
    case alreadyHeld(path: String, holder: DestinationLock.Holder)
    /// A lock file is there but this build cannot read it: truncated by a crash mid-write, or
    /// written by a Shelf that changed the format. Treated as held and never broken, because the
    /// one thing the lock protects is a delete loop, and refusing to prune costs disk while
    /// pruning against an unknown writer costs data (principle 3). The path is in the error so the
    /// user can be told which file to delete.
    case unreadable(path: String)
    /// The destination folder itself is not there — an unmounted drive, usually. Checked before
    /// anything is created, so locking a dead mount point cannot create `Shelf Backups/` inside an
    /// empty mount directory and leave a destination that looks initialised.
    case destinationUnreachable(path: String)
    case notWritable(path: String, underlying: String)
}

/// One writer at a time per destination: `<destination>/Shelf Backups/write.lock` (GitHub #25).
///
/// A prune is a delete loop over a store a snapshot run may be writing into, and the two orders
/// interleave badly. The engine writes objects *then* the manifest (so an interrupted run leaves
/// orphans rather than an unrestorable manifest), which means there is a window where an object is
/// on disk and nothing references it yet. A prune that reads the manifests before that window and
/// sweeps after it deletes an object the new snapshot needs. No amount of re-reading closes that by
/// itself, so both sides take this lock instead, and the prune holds it across *both* the read and
/// the sweep.
///
/// **Liveness is not something ShelfCore can answer.** Asking whether process 4242 is still running
/// means `kill(pid, 0)` or `proc_pidpath`, and this target may not import Darwin. So the probe is
/// injected, it defaults to `assumeAlive` — the answer that strands a lock rather than breaking a
/// live one — and `ShelfPlatform` supplies the real one. Three locks are never broken, whatever the
/// probe says:
///
/// - **One from another host.** A pid means nothing on the Mac that did not mint it, and a
///   destination can be a network share two Macs both back up to.
/// - **One from this very process.** It is either a run of ours still going or one of ours whose
///   release failed; breaking it would let two prunes inside one process run at once, which is the
///   exact thing being prevented.
/// - **One that will not parse.** See `unreadable`.
///
/// Pid reuse is the residual hole: a crashed run's pid can be taken by an unrelated process, whose
/// liveness then keeps the destination locked until the user deletes the file. That is the failure
/// that costs nothing but disk, which is the one to choose.
public struct DestinationLock: Sendable {
    /// `true` if that process is still running. See the note above on why this is injected.
    public typealias LivenessProbe = @Sendable (Int32) -> Bool

    /// The default: no lock is ever broken, so a crashed run has to be cleared by hand until
    /// `ShelfPlatform` passes a real probe.
    public static let assumeAlive: LivenessProbe = { _ in true }

    /// Visible rather than hidden, and inside the one folder Shelf creates, so a user told "the
    /// destination is busy" can find the file and delete it without `ls -a`.
    public static let lockFileName = "write.lock"

    /// What a lock is taken *for*. Stored as its raw string so a lock written by a future Shelf
    /// with a purpose this build has never heard of still decodes — an unknown purpose must read
    /// as "somebody is working here", not as a corrupt file that wedges the destination.
    public enum Purpose: String, Sendable, Equatable {
        case snapshot
        case prune
        case archive
    }

    /// The identity a lock is taken under. Separate from `Holder` so tests can claim a destination
    /// as a process that does not exist without pretending to be one.
    public struct Owner: Sendable, Equatable {
        public var processID: Int32
        /// As the machine reports it. It can change under DHCP, and a renamed Mac then cannot
        /// break its own old locks — the safe direction.
        public var host: String
        public var processName: String

        public init(processID: Int32, host: String, processName: String) {
            self.processID = processID
            self.host = host
            self.processName = processName
        }

        /// `ProcessInfo` only — all three of these exist wherever Foundation does.
        public static func current() -> Owner {
            let info = ProcessInfo.processInfo
            return Owner(
                processID: info.processIdentifier,
                host: info.hostName,
                processName: info.processName)
        }
    }

    /// The contents of the lock file.
    ///
    /// `token` is what makes releasing safe: a run whose lock was broken as stale, and which then
    /// finishes and tidies up, must not delete the lock the breaker is now holding. Release
    /// re-reads the file and only removes it when the token is still its own.
    public struct Holder: Codable, Sendable, Equatable {
        public var token: String
        public var processID: Int32
        public var host: String
        public var processName: String
        public var purpose: String
        public var acquiredAt: Date

        public init(
            token: String,
            processID: Int32,
            host: String,
            processName: String,
            purpose: String,
            acquiredAt: Date
        ) {
            self.token = token
            self.processID = processID
            self.host = host
            self.processName = processName
            self.purpose = purpose
            self.acquiredAt = acquiredAt
        }
    }

    /// Proof that this run holds the lock, to be handed back to `release`.
    public struct Claim: Sendable, Equatable {
        public var holder: Holder
        public var url: URL
    }

    public let destination: URL
    public let owner: Owner
    private let isRunning: LivenessProbe

    public init(
        destination: URL,
        owner: Owner = Owner.current(),
        isRunning: @escaping LivenessProbe = DestinationLock.assumeAlive
    ) {
        self.destination = destination
        self.owner = owner
        self.isRunning = isRunning
    }

    public var url: URL {
        DestinationLayout.storeFolder(in: destination)
            .appendingPathComponent(DestinationLock.lockFileName, isDirectory: false)
    }

    /// Who holds the destination, or `nil` when nobody does. Throws `unreadable` for a lock file
    /// that exists and will not parse, which is the same thing `acquire` would do.
    public func holder() throws -> Holder? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let decoded = try? DestinationLock.decoder().decode(Holder.self, from: data) else {
            throw DestinationLockError.unreadable(path: url.path)
        }
        return decoded
    }

    /// Takes the lock, or throws. It does **not** wait: a scheduled run that finds the destination
    /// busy should decline and try later, because the alternative is two runs queueing on a drive
    /// the user is about to unplug. A caller that wants to wait retries this.
    public func acquire(purpose: Purpose, now: Date = Date()) throws -> Claim {
        let fileManager = FileManager()
        guard ProjectLayout.isDirectory(destination, fileManager: fileManager) else {
            throw DestinationLockError.destinationUnreachable(path: destination.path)
        }
        let folder = DestinationLayout.storeFolder(in: destination)
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw DestinationLockError.notWritable(
                path: folder.path, underlying: String(describing: error))
        }

        let mine = Holder(
            token: UUID().uuidString,
            processID: owner.processID,
            host: owner.host,
            processName: owner.processName,
            purpose: purpose.rawValue,
            acquiredAt: now)
        let data = try encode(mine)

        if try create(data) { return Claim(holder: mine, url: url) }

        // Something is already there. Read it, decide whether it is a corpse, and if it is, clear
        // it and try once more. Removing a file that was just read is not atomic, so the second
        // attempt can still lose to another breaker — which is why losing it throws rather than
        // assuming the lock is ours.
        let existing = try holder()
        if let existing {
            guard existing.host == owner.host,
                  existing.processID != owner.processID,
                  !isRunning(existing.processID)
            else {
                throw DestinationLockError.alreadyHeld(path: url.path, holder: existing)
            }
            try? fileManager.removeItem(at: url)
        }
        if try create(data) { return Claim(holder: mine, url: url) }
        guard let winner = (try? holder()) ?? existing else {
            // The file was there, then gone, then there again, and is now gone: something other
            // than Shelf is writing to this folder. Not a lock we lost, so not `alreadyHeld`.
            throw DestinationLockError.notWritable(
                path: url.path, underlying: "the lock file keeps appearing and vanishing")
        }
        throw DestinationLockError.alreadyHeld(path: url.path, holder: winner)
    }

    /// Gives the lock back. Best-effort by design: a release that fails is a destination that
    /// stays locked, which the next run reports, and there is nothing the caller could usefully do
    /// about it mid-`defer`. `false` means the file was not ours any more, or would not go.
    @discardableResult
    public func release(_ claim: Claim) -> Bool {
        guard let current = try? holder(), current.token == claim.holder.token else { return false }
        do {
            try FileManager().removeItem(at: claim.url)
            return true
        } catch {
            return false
        }
    }

    /// The supported shape: the lock is released however the body leaves. `acquire`/`release`
    /// exist for runs that outlive one scope, such as an `async` snapshot.
    public func withLock<T>(
        purpose: Purpose,
        now: Date = Date(),
        _ body: () throws -> T
    ) throws -> T {
        let claim = try acquire(purpose: purpose, now: now)
        defer { release(claim) }
        return try body()
    }

    // MARK: - The exclusive create

    /// `true` when this call created the file, `false` when one was already there.
    ///
    /// `.withoutOverwriting` is the whole lock: Foundation opens with `O_EXCL`, so the test and
    /// the create are one syscall and two runs cannot both believe they won. Deliberately without
    /// `.atomic`, which would write a temp file and rename it over whatever is there — exactly the
    /// race this is avoiding.
    private func create(_ data: Data) throws -> Bool {
        do {
            try data.write(to: url, options: [.withoutOverwriting])
            return true
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            return false
        } catch {
            // Some volumes report a different code for an existing file, so believe the file
            // system over the error: if something is there now, this is contention, not a fault.
            if FileManager().fileExists(atPath: url.path) { return false }
            throw DestinationLockError.notWritable(
                path: url.path, underlying: String(describing: error))
        }
    }

    private func encode(_ holder: Holder) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(holder)
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
