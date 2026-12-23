import Foundation

/// One look at a file: the two facts a write in progress moves (DESIGN.md §5).
///
/// Equality is the whole point — "did anything change since the last look?" is `!=` — so this
/// carries nothing a write does not touch, and no URL: the policy is told which file it is
/// watching once, not on every observation.
public struct FileObservation: Sendable, Equatable {
    public var size: Int64
    /// The file system's modification time, or `.distantPast` when it did not report one. A missing
    /// mtime then simply never contributes a change, leaving size to decide.
    public var modified: Date

    public init(size: Int64, modified: Date) {
        self.size = size
        self.modified = modified
    }
}

/// What the policy makes of the looks so far.
public enum FileSettleVerdict: Sendable, Equatable {
    /// Size and mtime have not moved for a whole quiet period. The observation they agreed on comes
    /// back so the caller can check the file is still in that state after it has read it.
    case settled(FileObservation)
    /// Keep looking. `quietFor` is how long the file has been still, so a wait can be shown as
    /// progress rather than as a spinner.
    case keepWaiting(quietFor: TimeInterval)
    /// The file is no longer readable: deleted, renamed, or on a volume that went away. Reported
    /// rather than waited out, because nothing about it will change by looking again.
    case vanished
    /// Still changing when the overall timeout ran out. The caller is told, rather than being left
    /// waiting for ever behind a file something is writing continuously.
    case neverSettled(waitedFor: TimeInterval)

    public var isSettled: Bool {
        if case .settled = self { return true }
        return false
    }

    /// False only for `.keepWaiting`: the signal for a polling loop to go round again.
    public var isTerminal: Bool {
        switch self {
        case .settled, .vanished, .neverSettled: true
        case .keepWaiting: false
        }
    }

    /// The observation a settled verdict agreed on, `nil` otherwise.
    public var settledObservation: FileObservation? {
        if case .settled(let observation) = self { return observation }
        return nil
    }
}

/// Decides when a file has stopped being written, so a snapshot never stores a half-saved set
/// (DESIGN.md §5: "wait until its size and modification time have been stable for a few seconds").
///
/// Live rewrites an `.als` in place. Copy one mid-save and what lands in the object store is a torn
/// file that hashes, verifies and restores perfectly — the worst failure a backup tool can have,
/// because nothing downstream can tell it from a good copy. The only cheap defence is to watch the
/// two facts a write moves and wait for them to stop moving.
///
/// The rule itself is `Tracker.observe`: a pure step from (observation, time) to a verdict, with
/// both the stat and the sleep injected. That shape is the point. "A file that keeps changing is
/// never considered settled" is then a test that runs in microseconds instead of one that really
/// waits seconds, and `waitForSettle` is a thin loop around the same step rather than a `sleep`
/// buried in the snapshot engine where no test can reach it.
///
/// Deliberately *not* done: settling at once when mtime is already older than the quiet period.
/// It would save a few seconds per set, but network shares coalesce and cache attribute updates, so
/// a stale mtime would read as "the write finished" in exactly the case where tearing is likeliest.
public struct FileSettlePolicy: Sendable {
    /// How long size and mtime must both hold still. DESIGN.md's "a few seconds".
    public var quietPeriod: TimeInterval
    /// How long to keep looking before giving up. A set being written continuously (an export, a
    /// recording still running) must not hold a backup run open for ever.
    public var timeout: TimeInterval
    /// How long `waitForSettle` waits between looks. Not used by the pure step, which is handed the
    /// time of each look.
    public var pollInterval: TimeInterval

    public init(
        quietPeriod: TimeInterval = 3,
        timeout: TimeInterval = 60,
        pollInterval: TimeInterval = 0.5
    ) {
        self.quietPeriod = max(0, quietPeriod)
        self.timeout = max(0, timeout)
        self.pollInterval = max(0.001, pollInterval)
    }

    // MARK: - The pure rule

    public func tracker(startedAt now: Date) -> Tracker {
        Tracker(policy: self, startedAt: now)
    }

    /// One file's worth of waiting, as a value: feed it looks with `observe` and it answers each
    /// time. Holds no file manager, no clock and no URL, so it is `Sendable` and testable without
    /// a disk or a drive (Swift 6: `FileManager` is not `Sendable` and must not be stored here).
    public struct Tracker: Sendable {
        public let policy: FileSettlePolicy
        /// The first look's time, which the timeout is measured from.
        public let startedAt: Date
        /// The most recent look, `nil` before the first one.
        public private(set) var lastObservation: FileObservation?
        /// When the file last looked different from the look before it. The first look counts as a
        /// change, so a file is never settled until it has held still for a full quiet period after
        /// Shelf started watching — Shelf cannot know whether a write finished a minute or a
        /// millisecond before it arrived.
        public private(set) var lastChangeAt: Date

        init(policy: FileSettlePolicy, startedAt: Date) {
            self.policy = policy
            self.startedAt = startedAt
            self.lastChangeAt = startedAt
        }

        /// The decision, for one look at the file at time `now`. `nil` means the file could not be
        /// read at all.
        public mutating func observe(_ observation: FileObservation?, at now: Date) -> FileSettleVerdict {
            guard let observation else { return .vanished }
            if lastObservation != observation {
                lastObservation = observation
                lastChangeAt = now
            }
            // Settling wins a tie with the deadline: a file that went quiet exactly as time ran out
            // is safe to copy, and calling that a failure would strand a backup for no reason.
            let quietFor = now.timeIntervalSince(lastChangeAt)
            if quietFor >= policy.quietPeriod { return .settled(observation) }
            let waitedFor = now.timeIntervalSince(startedAt)
            if waitedFor >= policy.timeout { return .neverSettled(waitedFor: waitedFor) }
            return .keepWaiting(quietFor: quietFor)
        }
    }

    /// Replays a scripted series of looks taken at a fixed interval — the same sequence
    /// `waitForSettle` would see, with both the file and the clock written down.
    ///
    /// Stops at the first terminal verdict. If the script runs out first the last `.keepWaiting`
    /// comes back, which is itself the answer to "was this still changing?".
    public func verdict(
        replaying looks: [FileObservation?],
        startingAt start: Date,
        every interval: TimeInterval? = nil
    ) -> FileSettleVerdict {
        let step = interval ?? pollInterval
        var tracker = tracker(startedAt: start)
        var verdict = FileSettleVerdict.keepWaiting(quietFor: 0)
        for (index, look) in looks.enumerated() {
            verdict = tracker.observe(look, at: start.addingTimeInterval(Double(index) * step))
            if verdict.isTerminal { break }
        }
        return verdict
    }

    // MARK: - The real wait

    /// Reads one look at a file. Returns `nil` when the file cannot be read, which the policy
    /// treats as gone.
    public typealias Observer = @Sendable (URL) -> FileObservation?
    /// Waits for a number of seconds. Injected so a test never actually waits.
    public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void
    /// Reads the current time. Injected for the same reason.
    public typealias Now = @Sendable () -> Date

    /// Polls `url` until it settles, vanishes or the timeout passes.
    ///
    /// Implemented entirely in terms of `Tracker.observe`, so the behaviour the tests pin down is
    /// the behaviour that runs. Throws `CancellationError` when the surrounding `Task` is cancelled,
    /// like `ProjectScanner`: a backup the user stopped must not sit here for the rest of a timeout.
    public func waitForSettle(
        _ url: URL,
        observe: Observer = FileSettlePolicy.statFile,
        sleep: Sleeper = FileSettlePolicy.taskSleep,
        now: Now = FileSettlePolicy.systemClock
    ) async throws -> FileSettleVerdict {
        var tracker = tracker(startedAt: now())
        while true {
            try Task.checkCancellation()
            let verdict = tracker.observe(observe(url), at: now())
            if verdict.isTerminal { return verdict }
            try await sleep(pollInterval)
        }
    }

    /// The real reader.
    ///
    /// `FileManager.attributesOfItem` rather than `URL.resourceValues` because `NSURL` caches
    /// resource values: a poller that keeps asking the same `URL` object risks being handed the
    /// first look for ever, which would make every file look settled. A fresh `FileManager` per
    /// call, as `ObjectStore` and `ProjectScanner` do, because it is not `Sendable`.
    public static let statFile: Observer = { url in
        let fileManager = FileManager()
        guard let attributes = try? fileManager.attributesOfItem(
            atPath: url.path(percentEncoded: false))
        else { return nil }
        return FileObservation(
            size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            modified: (attributes[.modificationDate] as? Date) ?? .distantPast)
    }

    public static let taskSleep: Sleeper = { seconds in
        try await Task.sleep(for: .seconds(seconds))
    }

    public static let systemClock: Now = { Date() }
}
