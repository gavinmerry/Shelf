import Foundation

// MARK: - What a run was started by

/// The three ways a backup run begins (DESIGN.md §5, "Triggers").
public enum BackupTrigger: String, Sendable, Equatable, Codable, CaseIterable {
    /// Ableton Live quit. `LiveQuitWatcher` in ShelfPlatform reports it; the engine's settle step
    /// is what waits for Live's writes to finish.
    case liveQuit
    /// The daily time in the Backup rules panel (DESIGN.md §3.3).
    case daily
    /// "Back up N changed", "Back up now", "Back up this project now" (§3.1, §3.2, §3.3).
    case manual

    /// Whether the trigger backs up only the projects `BackupChangeState` calls changed.
    ///
    /// **Manual is deliberately not filtered.** The user pressed the button, so the project is
    /// visited whatever the proxy below thinks — and because `SnapshotEngine` compares content
    /// digests, a project that really is unchanged costs a walk and writes nothing, which is the
    /// honest answer rather than a refusal. The two automatic triggers *are* filtered: visiting
    /// every project of a 200-project library on every Live quit is exactly the cost the change
    /// proxy exists to avoid.
    public var coversChangedProjectsOnly: Bool {
        switch self {
        case .liveQuit, .daily: true
        case .manual: false
        }
    }
}

// MARK: - "Changed since backup"

/// Everything the rule below needs about one project, and nothing it has to open a folder to learn.
///
/// Three dates and two flags, all of them already in the database after a Phase 1 scan:
///
/// - `latestContentChangeAt` is `MAX(set_file.mtime)` and `MAX(bounce.mtime)` for the project —
///   every `.als` including the ones in `Backup/` (a snapshot includes that folder too, see
///   `SnapshotFileLister.Options.includesLiveBackupFolder`) and every bounce the scan found.
/// - `lastConfirmedAt` is the newest snapshot's `verified_at ?? created_at` for the destination, or
///   destinations, the caller means. See the note on latching below — `created_at` alone is not
///   enough.
/// - `isArchived` is `project.archived`.
///
/// Assembled by the caller in one read, which is what makes the Library's BACKUP column affordable
/// for every row (DESIGN.md §3.1).
public struct ProjectBackupFacts: Sendable, Equatable, Identifiable {
    public var projectID: Int64
    /// Carried so a run can be started straight from the answer: `SnapshotEngine.snapshot` takes a
    /// folder and a display name, not a row id.
    public var folderPath: String
    public var displayName: String
    /// The newest modification time the scan recorded for anything in the project folder.
    public var latestContentChangeAt: Date?
    /// The last time Shelf *confirmed* a destination held this project's current bytes.
    public var lastConfirmedAt: Date?
    /// DESIGN.md §6.5: the original folder may have been moved to the Bin, so there is nothing left
    /// to back up and nothing to compare.
    public var isArchived: Bool

    public var id: Int64 { projectID }

    public init(
        projectID: Int64,
        folderPath: String,
        displayName: String,
        latestContentChangeAt: Date? = nil,
        lastConfirmedAt: Date? = nil,
        isArchived: Bool = false
    ) {
        self.projectID = projectID
        self.folderPath = folderPath
        self.displayName = displayName
        self.latestContentChangeAt = latestContentChangeAt
        self.lastConfirmedAt = lastConfirmedAt
        self.isArchived = isArchived
    }

    /// `lastConfirmedAt` for one snapshot row: when the run last *verified* the destination still
    /// matches, falling back to when it was written.
    ///
    /// A run that ends `SnapshotOutcome.Result.unchanged` writes no new row, so the only way it can
    /// record "still identical, checked just now" is by stamping `verified_at` on the snapshot it
    /// matched (`SnapshotStore.markVerified`). Whoever runs the engine must do that, or a project
    /// saved *during* a run latches: the set's mtime ends up later than that run's `created_at`,
    /// every later run matches the digest and writes nothing, and the row reads "Changed since
    /// backup" for ever.
    public static func lastConfirmed(_ snapshot: SnapshotRecord?) -> Date? {
        guard let snapshot else { return nil }
        return snapshot.verifiedAt ?? snapshot.createdAt
    }
}

/// What the Library's BACKUP column, the "Back up N changed" badge and §3.3's timeline all mean by
/// "changed since backup" — defined once, here, because the spec never defines it.
///
/// **The rule is one comparison: the newest content change the scan recorded against the last time
/// a destination was confirmed to hold this project.** Later means changed. That is the same idea
/// `SnapshotEngine` already uses to skip a project — "does what is on disk still match the last
/// snapshot?" — answered from two dates instead of by hashing a folder full of audio, because the
/// Library shows this for every row and may not walk 200 projects to draw a table.
///
/// **It is a proxy, and it is wrong in two directions.** Both are worth stating, because which way
/// a mistake falls is the whole argument for the rule:
///
/// - **It can say `changed` when nothing changed.** A set rewritten with identical bytes, a file
///   copied back with a fresh mtime, a touch. The cost is one wasted walk: the engine compares
///   content digests, finds a match and writes nothing. Annoying, never wrong.
/// - **It can say `backedUp` when something did change**, which is the dangerous direction, and it
///   happens whenever the change is in a file the scan does not record a time for — a sample added
///   under `Samples/`, a file *deleted* (deleting the newest set lowers the maximum), a set
///   restored from a copy that preserved its old mtime — or when the scan itself is stale because
///   the user turned folder watching off and has not rescanned. The automatic triggers therefore
///   rescan before they ask, and nothing here is allowed to *prevent* a manual backup
///   (`BackupTrigger.coversChangedProjectsOnly`).
///
/// A project with no recorded content time at all falls to `changed`, not to `backedUp`, for the
/// same reason: with no evidence either way, the answer that costs a walk beats the answer that
/// quietly skips a project for ever.
public enum BackupChangeState: Sendable, Equatable {
    /// §6.5: the project lives in its archive zip now. Nothing to back up, nothing to compare —
    /// §3.1's column shows the archive's destinations instead.
    case archived
    /// No snapshot has ever been confirmed. "Never", in red (§3.1).
    case neverBackedUp
    /// The destination holds the project's current bytes as far as Shelf knows. §3.1's column shows
    /// this date as a time.
    case backedUp(at: Date)
    /// Something has changed since. Amber (§2's `warning` token). `at` is the newest change the scan
    /// recorded, and is `nil` only when the scan has recorded none.
    case changed(at: Date?)

    /// Whether an automatic run should visit this project.
    public var needsBackup: Bool {
        switch self {
        case .changed, .neverBackedUp: true
        case .backedUp, .archived: false
        }
    }

    /// The time §3.1's column shows, when it has one.
    public var lastBackupAt: Date? {
        if case .backedUp(let date) = self { return date }
        return nil
    }
}

extension ProjectBackupFacts {
    /// The rule. See `BackupChangeState` for what it can get wrong.
    public var changeState: BackupChangeState {
        if isArchived { return .archived }
        guard let lastConfirmedAt else { return .neverBackedUp }
        guard let latestContentChangeAt else { return .changed(at: nil) }
        return latestContentChangeAt > lastConfirmedAt
            ? .changed(at: latestContentChangeAt)
            : .backedUp(at: lastConfirmedAt)
    }

    public var needsBackup: Bool { changeState.needsBackup }
}

// MARK: - The daily time

/// A wall-clock time of day, as the Backup rules panel shows it ("Daily at 07:00").
///
/// Held as hour and minute rather than as a `Date` or a `DateComponents` for the reason
/// `BackupStamp` gives: this is a time the user typed, not an instant, and it must mean 07:00
/// locally whatever zone the Mac is in today. Turning it into an instant needs a day and a calendar,
/// which is `instant(onDayOf:in:)`.
public struct BackupDailyTime: Sendable, Equatable, Codable, Comparable, CustomStringConvertible {
    public let hour: Int
    public let minute: Int

    /// The mockup's default (`design/source/Backups.dc.html`: "Daily at 07:00").
    public static let sevenInTheMorning = BackupDailyTime(hour: 7, minute: 0)

    /// Out-of-range values are clamped rather than refused, like `SnapshotRetentionPolicy`: this
    /// comes out of a text field, and a 25 that someone typed should become 23:59, not an error the
    /// Settings screen has to render.
    public init(hour: Int, minute: Int) {
        self.hour = min(max(0, hour), 23)
        self.minute = min(max(0, minute), 59)
    }

    /// Parses exactly `HH:mm` (and `H:mm`), with no formatter: `DateFormatter` would drag a locale
    /// into a value that has none, and this target builds where ICU may not.
    public init?(_ text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].count == 2 else { return nil }
        guard let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute)
        else { return nil }
        self.init(hour: hour, minute: minute)
    }

    public var description: String {
        func pad(_ value: Int) -> String { value < 10 ? "0\(value)" : String(value) }
        return "\(pad(hour)):\(pad(minute))"
    }

    public var minutesFromMidnight: Int { hour * 60 + minute }

    public static func < (lhs: BackupDailyTime, rhs: BackupDailyTime) -> Bool {
        lhs.minutesFromMidnight < rhs.minutesFromMidnight
    }

    /// Stored as `"07:00"` so a settings dump is readable and hand-editable. An unparsable string
    /// falls back to the shipped default rather than throwing, the same choice
    /// `SnapshotRetentionPolicy` makes for a missing field: a typo in one stored value must not make
    /// the whole Backup rules panel unreadable.
    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        self = BackupDailyTime(text) ?? .sevenInTheMorning
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    /// This time of day on the day that holds `date`.
    ///
    /// `nil` only if the calendar refuses the arithmetic. On a spring-forward day where this time
    /// does not exist the next valid instant comes back instead (`matchingPolicy: .nextTime`), so a
    /// 02:30 run happens at 03:00 that day rather than being skipped.
    public func instant(onDayOf date: Date, in calendar: Calendar) -> Date? {
        calendar.date(
            bySettingHour: hour,
            minute: minute,
            second: 0,
            of: calendar.startOfDay(for: date),
            matchingPolicy: .nextTime,
            direction: .forward)
    }
}

// MARK: - The rules

/// The Backup rules panel (DESIGN.md §3.3), minus the two settings that are not about *when*.
///
/// **Global, not per destination.** DESIGN.md §11 settles this: the mockup's "Weekly · Sun 02:00"
/// on the NAS card is flavour text and a confirmed open question (GitHub #18), §9's `destination`
/// has no schedule column, and nothing here adds one. Per-destination schedules stay additive.
public struct BackupSchedulePolicy: Sendable, Equatable, Codable {
    /// "Back up when Live quits", on by default as the mockup has it.
    public var backsUpWhenLiveQuits: Bool
    /// "Daily at HH:mm (changed projects only)", on by default.
    public var runsDaily: Bool
    public var dailyTime: BackupDailyTime
    /// How soon after one Live-quit run the next may start.
    ///
    /// Not a setting and not in the panel: it exists because Live quitting is not always one event.
    /// A crash-and-relaunch, or the user quitting two Live windows in a row, fires the notification
    /// twice within seconds, and the second run would spend its settle period fighting the first
    /// over the same files for no new bytes.
    public var minimumQuitInterval: TimeInterval

    /// What ships: the mockup's rules, with the quit guard.
    public static let standard = BackupSchedulePolicy()

    public init(
        backsUpWhenLiveQuits: Bool = true,
        runsDaily: Bool = true,
        dailyTime: BackupDailyTime = .sevenInTheMorning,
        minimumQuitInterval: TimeInterval = 60
    ) {
        self.backsUpWhenLiveQuits = backsUpWhenLiveQuits
        self.runsDaily = runsDaily
        self.dailyTime = dailyTime
        self.minimumQuitInterval = max(0, minimumQuitInterval)
    }
}

/// Whether the daily run is due, and when to ask again if not.
public enum DailyRunDecision: Sendable, Equatable {
    /// The daily rule is switched off.
    case off
    /// Start a run now. `scheduledFor` is the instant it was *due*, not `now`, so a run started at
    /// 11:04 after a sleeping Mac is still filed as the 07:00 run.
    case due(scheduledFor: Date)
    /// Nothing to do until this instant. What a timer should be set for, and what a Settings line
    /// means by "next run".
    case notUntil(Date)

    public var isDue: Bool {
        if case .due = self { return true }
        return false
    }

    /// The instant the run was due, for a run that is due.
    public var scheduledFor: Date? {
        if case .due(let date) = self { return date }
        return nil
    }

    /// When a caller should look again, for a decision that is not due.
    public var nextRunAt: Date? {
        if case .notUntil(let date) = self { return date }
        return nil
    }
}

/// Whether a Live quit should start a run.
public enum QuitRunDecision: Sendable, Equatable {
    case off
    case due
    /// A quit run finished less than `minimumQuitInterval` ago.
    case tooSoon(nextAt: Date)

    public var isDue: Bool { self == .due }
}

/// When a backup run is due, and which projects it covers (DESIGN.md §5, §3.1, §3.3; GitHub #27).
///
/// Everything here is a pure function of values the caller already has — `(now, last run, policy)`
/// for the schedule, three dates for the change state. No timer, no `Date()`, no database and no
/// file manager, so "a daily run does not fire twice in one day" is a unit test that runs in
/// microseconds instead of a 24-hour one that cannot. The timer that asks these questions, and the
/// runner that acts on the answers, live in the app.
public enum BackupSchedule {
    // MARK: - The daily run

    /// Is the daily run due?
    ///
    /// Due once today's time has passed and no run has happened since it. Three consequences, each
    /// of them deliberate:
    ///
    /// - **Not twice in one day.** A run recorded at or after today's scheduled instant answers
    ///   `notUntil` tomorrow, however many times it is asked.
    /// - **One catch-up, not a queue.** A Mac asleep at 07:00 and woken at 11:00 runs once; a Mac
    ///   off for a week also runs once, because the question is only ever about today's instant.
    /// - **A clock moved backwards skips a day rather than looping.** A `lastRunAt` in the future is
    ///   still "since today's time", so the answer is `notUntil` tomorrow. Missing one run is the
    ///   safe failure; a run every time the app asks is not.
    ///
    /// `lastRunAt` is the daily trigger's own bookkeeping
    /// (`BackupSettingsKeys.lastDailyRunAt`), not something to derive from the `snapshot` table: a
    /// run where nothing had changed writes no row at all, so a table-derived answer would stay
    /// stale and re-fire the run every time the app looked.
    public static func dailyDecision(
        now: Date,
        lastRunAt: Date?,
        policy: BackupSchedulePolicy,
        timeZone: TimeZone
    ) -> DailyRunDecision {
        guard policy.runsDaily else { return .off }
        let calendar = SnapshotRetention.calendar(in: timeZone)
        guard let today = policy.dailyTime.instant(onDayOf: now, in: calendar) else { return .off }

        guard now >= today else { return .notUntil(today) }
        guard let lastRunAt, lastRunAt >= today else { return .due(scheduledFor: today) }
        return .notUntil(nextRunAfterToday(today, now: now, policy: policy, calendar: calendar))
    }

    /// Tomorrow's scheduled instant. Computed by adding a day to the *day*, then re-reading the time
    /// of day, so an hour added or lost to a clock change does not move the run to 06:00 or 08:00.
    private static func nextRunAfterToday(
        _ today: Date,
        now: Date,
        policy: BackupSchedulePolicy,
        calendar: Calendar
    ) -> Date {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)),
              let instant = policy.dailyTime.instant(onDayOf: tomorrow, in: calendar)
        else { return today.addingTimeInterval(24 * 60 * 60) }
        return instant
    }

    // MARK: - The Live-quit run

    /// Should this Live quit start a run? `lastRunAt` is
    /// `BackupSettingsKeys.lastLiveQuitRunAt`, for the same reason the daily rule keeps its own.
    public static func quitDecision(
        now: Date,
        lastRunAt: Date?,
        policy: BackupSchedulePolicy
    ) -> QuitRunDecision {
        guard policy.backsUpWhenLiveQuits else { return .off }
        guard let lastRunAt, policy.minimumQuitInterval > 0 else { return .due }
        let nextAt = lastRunAt.addingTimeInterval(policy.minimumQuitInterval)
        // A `lastRunAt` in the future (a clock moved back) blocks for at most one interval, which is
        // the same answer as two quits in quick succession and needs no special case.
        return now >= nextAt ? .due : .tooSoon(nextAt: nextAt)
    }

    // MARK: - Which projects a run covers

    /// The projects a run of `trigger` should visit, in the order they were handed over.
    ///
    /// Archived projects are never visited, whatever the trigger: §6.5 may have moved the original
    /// folder to the Bin, and the engine would only throw `projectFolderMissing`.
    public static func projects(
        needingBackupFrom facts: [ProjectBackupFacts],
        for trigger: BackupTrigger
    ) -> [ProjectBackupFacts] {
        facts.filter { project in
            guard !project.isArchived else { return false }
            return trigger.coversChangedProjectsOnly ? project.needsBackup : true
        }
    }

    /// The N in §3.1's "Back up N changed" button and its "Changed since backup" sidebar badge.
    ///
    /// Counts never-backed-up projects too: both need the same button pressed, and a library with
    /// no backups yet showing "Back up 0 changed" would be the one case where the button matters
    /// most.
    public static func changedCount(_ facts: [ProjectBackupFacts]) -> Int {
        facts.reduce(0) { $0 + ($1.needsBackup ? 1 : 0) }
    }
}
