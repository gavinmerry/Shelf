import Foundation

/// The Backup rules panel's settings (DESIGN.md §3.3, §5), as typed `settings(key, value_json)`
/// keys. Adding a key needs no migration, which is the point of that table.
///
/// Kept apart from `SettingsKeys` only because those are Phase 1's; the key names share the
/// `backup.` prefix instead, so one `allRawValues()` dump groups them.
///
/// **Global rules, not per-destination schedules** (DESIGN.md §11, GitHub #18): there is one
/// "Live quits" switch, one daily time and one retention policy for every destination, and no key
/// here is scoped to a destination id.
public enum BackupSettingsKeys {
    // MARK: - The rules the user sets

    /// "Back up when Live quits" — on, as the mockup has it. `LiveQuitWatcher` is what notices.
    public static let backUpWhenLiveQuits = SettingsKey("backup.on_live_quit", default: true)

    /// "Daily at HH:mm (changed projects only)" — on.
    public static let runsDaily = SettingsKey("backup.daily_enabled", default: true)

    /// The time of day, stored as `"07:00"` (`design/source/Backups.dc.html`).
    public static let dailyTime = SettingsKey(
        "backup.daily_time", default: BackupDailyTime.sevenInTheMorning)

    /// "Also copy library samples into snapshots" — **off**, per DESIGN.md §5: "the user's sample
    /// library is synced separately". Read by `SnapshotEngine.Options.copiesLibrarySamples`.
    public static let copiesLibrarySamples = SettingsKey(
        "backup.copy_library_samples", default: false)

    /// "Keep snapshots: daily 30 · weekly 26 · forever".
    ///
    /// One key holding both counts rather than two, because `SnapshotRetentionPolicy` is already the
    /// value `SnapshotRetention.plan` takes, already clamps and already falls back to `standard`
    /// for a missing field. Two keys would mean a pair that can be half-written, and a second place
    /// to decide what a zero means.
    public static let retention = SettingsKey(
        "backup.retention", default: SnapshotRetentionPolicy.standard)

    // MARK: - What the triggers remember

    /// When the daily run last happened. Bookkeeping, not a rule: it has no UI beyond "last run".
    ///
    /// It cannot be derived from the `snapshot` table. A daily run over a library where nothing has
    /// changed writes no row at all (`SnapshotOutcome.Result.unchanged`), so the newest `created_at`
    /// would stay at yesterday and `BackupSchedule.dailyDecision` would answer "due" every time the
    /// app asked for the rest of the day.
    public static let lastDailyRunAt = SettingsKey<Date?>("backup.last_daily_run_at", default: nil)

    /// When a Live quit last started a run, for `BackupSchedulePolicy.minimumQuitInterval`.
    public static let lastLiveQuitRunAt = SettingsKey<Date?>(
        "backup.last_live_quit_run_at", default: nil)
}

extension SettingsStore {
    /// The three schedule settings as one value, so a caller asking "is a run due?" makes one hop
    /// rather than three and cannot read a half-changed set of rules.
    ///
    /// `minimumQuitInterval` is not stored: it is not a user setting, so it comes from the policy's
    /// own default every time.
    public func backupSchedulePolicy() async throws -> BackupSchedulePolicy {
        BackupSchedulePolicy(
            backsUpWhenLiveQuits: try await value(for: BackupSettingsKeys.backUpWhenLiveQuits),
            runsDaily: try await value(for: BackupSettingsKeys.runsDaily),
            dailyTime: try await value(for: BackupSettingsKeys.dailyTime))
    }

    /// Writes the three keys back. Not a transaction: each key is its own row and the Backup rules
    /// panel changes one switch at a time, so a partial write is simply the switch that moved.
    public func setBackupSchedulePolicy(_ policy: BackupSchedulePolicy) async throws {
        try await setValue(policy.backsUpWhenLiveQuits, for: BackupSettingsKeys.backUpWhenLiveQuits)
        try await setValue(policy.runsDaily, for: BackupSettingsKeys.runsDaily)
        try await setValue(policy.dailyTime, for: BackupSettingsKeys.dailyTime)
    }
}
