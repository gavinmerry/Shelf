import Foundation
import ShelfCore

/// Wording and number formatting for Backups & health (DESIGN.md §3.3).
///
/// Pure functions over values, so every sentence the screen can show is a test rather than a
/// drive somebody has to unplug. Numbers come back as their own fragments wherever the view has
/// to set them monospaced (DESIGN.md §2).
enum BackupText {
    // MARK: - Destination cards

    /// `("382 GB", "1 TB")` for the card's meta row.
    ///
    /// Nil when the volume did not report capacity. That is not the same as reporting zero, and
    /// an unknown figure must never be drawn as an empty or a full bar
    /// (`DestinationProbe.availableCapacityBytes`).
    static func capacity(usedBytes: Int64?, totalBytes: Int64?) -> (used: String, total: String)? {
        guard let usedBytes, let totalBytes, totalBytes > 0 else { return nil }
        return (ShelfFormat.fileSize(usedBytes), ShelfFormat.fileSize(totalBytes))
    }

    static let capacityUnknown = "Capacity not reported"

    /// The same facts as one sentence, for the bar's `accessibilityValue` (GitHub #3: a meter
    /// nobody can read back is a meter that is not there).
    static func capacitySentence(
        usedBytes: Int64?,
        totalBytes: Int64?,
        fractionUsed: Double?
    ) -> String {
        guard let pair = capacity(usedBytes: usedBytes, totalBytes: totalBytes) else {
            return capacityUnknown
        }
        guard let fractionUsed else { return "\(pair.used) of \(pair.total) used" }
        let percent = Int((fractionUsed * 100).rounded())
        return "\(pair.used) of \(pair.total) used, \(percent)%"
    }

    static let neverRun = "No backup has run yet"

    /// "Last run today 07:00", or the plain truth when nothing has ever run. Shelf never invents
    /// a time for a run that did not happen.
    static func lastRun(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return neverRun }
        return "Last run \(PluginDateText.lastChecked(date, now: now))"
    }

    /// What the user filed the folder as, and what Shelf will use it for. Both are the user's
    /// own choices, never something Shelf detected (DESIGN.md principle 6).
    static func roles(useForBackups: Bool, useForArchives: Bool) -> String {
        switch (useForBackups, useForArchives) {
        case (true, true): "Backups and archives"
        case (true, false): "Backups only"
        case (false, true): "Archives only"
        case (false, false): "Not in use"
        }
    }

    /// When this destination gets written to, from the one global schedule.
    ///
    /// The mockup's NAS card reads "Weekly · Sun 02:00" and its SSD card does not, which reads as a
    /// schedule per destination. It is not one: DESIGN.md §11 settles that there is a single rule
    /// for every destination marked for backups, so the card shows **that** rule rather than a
    /// time nothing would ever honour (GitHub #18).
    ///
    /// `nil` for a folder that is not used for backups: an archives-only destination has no
    /// schedule, and inventing one for it would be the same mistake in a new place.
    static func schedule(_ policy: BackupSchedulePolicy, useForBackups: Bool) -> String? {
        guard useForBackups else { return nil }
        let daily = "daily at \(policy.dailyTime.description)"
        switch (policy.runsDaily, policy.backsUpWhenLiveQuits) {
        case (true, true): return "Backed up \(daily) and when Live quits"
        case (true, false): return "Backed up \(daily)"
        case (false, true): return "Backed up when Live quits"
        case (false, false): return "Backed up only when you ask"
        }
    }

    /// Said once under the cards, because the line above is on every one of them.
    ///
    /// It also answers the other half of GitHub #18: a run writes to **every** destination marked
    /// for backups. There is no nominated primary — `destination` has no such column and
    /// `DestinationStore.destinationsForBackups()` returns all of them.
    static let scheduleIsGlobal =
        "One schedule covers every destination marked for backups. Change it in Backup rules."

    // MARK: - Snapshots

    /// "Today 07:00", "Yesterday 23:14", "8 Nov 07:00", "14 Oct 2024 07:00" — the timeline's
    /// ladder. `ProjectDateText.stamp` drops the time once a date is older than yesterday, and a
    /// snapshot row needs it.
    static func timelineStamp(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "Today \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return "\(date.formatted(.dateTime.day().month(.abbreviated))) \(time)"
        }
        return "\(date.formatted(.dateTime.day().month(.abbreviated).year())) \(time)"
    }

    /// The Library's BACKUP column (DESIGN.md §3.1, GitHub #59).
    ///
    /// The decision is `BackupChangeState`'s, in ShelfCore, so the column and the automatic
    /// triggers cannot disagree about whether a project needs backing up — which they would if the
    /// column read the dates for itself. Only the wording is here.
    ///
    /// Two of §3.1's five states are deliberately absent. **"On NAS + cloud"** needs to know
    /// *which* destinations hold a project, and `ProjectBackupFacts` carries one date across all of
    /// them; **"Ready to archive"** is a judgement about a finished project, not about its backups.
    /// Both are tracked separately rather than faked from what is here.
    static func backupColumn(
        _ state: BackupChangeState,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        switch state {
        case .archived: ShelfGlyph.emDash
        case .neverBackedUp: "Never"
        case .changed: "Changed since backup"
        case let .backedUp(at): timelineStamp(at, now: now, calendar: calendar)
        }
    }

    /// What the column's text is explaining, for the tooltip. The column is narrow and three of
    /// these four need a sentence.
    static func backupColumnHelp(_ state: BackupChangeState) -> String {
        switch state {
        case .archived:
            "Archived projects are not backed up \(ShelfGlyph.emDash) the archive zip holds them."
        case .neverBackedUp:
            "No destination has ever been confirmed to hold this project."
        case let .changed(at):
            at == nil
                ? "The scan has recorded no change times for this project, so Shelf assumes it needs backing up."
                : "This project has been saved since a destination was last confirmed to hold it."
        case .backedUp:
            "A destination was confirmed to hold this project\(ShelfGlyph.apostrophe)s current files."
        }
    }

    static func files(_ count: Int) -> String {
        "\(ShelfFormat.count(count)) \(count == 1 ? "file" : "files")"
    }

    /// "+38 MB new". A run that copied nothing says so: every file was already in the object
    /// store, which is the point of a de-duplicated snapshot (DESIGN.md §5).
    static func bytesAdded(_ bytes: Int64) -> String {
        bytes > 0 ? "+\(ShelfFormat.fileSize(bytes)) new" : "nothing new to copy"
    }

    /// The amber line under "Snapshots · <project>".
    ///
    /// A timestamp comparison and nothing more: Shelf says the set was *saved* after the last
    /// snapshot, not that its contents differ. Deciding what "changed since backup" means for a
    /// backup run is the trigger work (GitHub #27), and this must not pre-empt it.
    static func savedSinceLastSnapshot(lastModified: Date?, lastSnapshot: Date?) -> String? {
        guard let lastSnapshot else { return nil }
        guard let lastModified, lastModified > lastSnapshot else { return nil }
        return "Saved since the last snapshot, on \(timelineStamp(lastModified).lowercasedFirst())"
    }

    static let restoreFootnote =
        "Restore always makes a copy next to the original (e.g. \(ShelfGlyph.leftQuote)Night Bus "
        + "Home (restored 2 Nov)\(ShelfGlyph.rightQuote)), so nothing is overwritten."

    static let deduplicationNote =
        "Identical files are stored once, so 40 snapshots of a project cost little more than one."

    /// `daily 30 · weekly 26 · forever`, or `· monthly` when the tail is being thinned.
    ///
    /// The tail word is not decoration. This read "forever" unconditionally until the tail became
    /// a choice (GitHub #25), at which point it would have described a policy that deletes
    /// history as one that keeps it — the panel lying about the destructive option being exactly
    /// the wrong way round.
    static func retentionSummary(_ policy: SnapshotRetentionPolicy) -> String {
        let tail = policy.tail == .monthly ? "monthly" : "forever"
        return "daily \(policy.dailyCount) · weekly \(policy.weeklyCount) · \(tail)"
    }

    // MARK: - What a manual run did (GitHub #48)

    /// Counts snapshots, not projects: one project written to two destinations is two snapshots,
    /// and saying "1 project backed up" while two copies were made would under-report the work.
    static func summaryTitle(_ summary: BackupRunner.Summary) -> String {
        guard summary.failures.isEmpty else {
            let count = summary.failures.count
            return "\(count) destination\(count == 1 ? "" : "s") could not be written"
        }
        if summary.written == 0 && summary.unchanged > 0 {
            // The honest headline for the common case: nothing changed, so nothing was copied.
            return "Already backed up"
        }
        if summary.written == 0 {
            return "Nothing to back up"
        }
        return "Backed up \(summary.written) snapshot\(summary.written == 1 ? "" : "s")"
    }

    static func summaryMessage(_ summary: BackupRunner.Summary) -> String {
        var parts: [String] = []
        if summary.unchanged > 0 {
            parts.append(
                "\(summary.unchanged) \(summary.unchanged == 1 ? "copy was" : "copies were") "
                + "already identical, so nothing was rewritten")
        }
        if summary.projectsVisited > 0 {
            parts.append(
                "\(summary.projectsVisited) project\(summary.projectsVisited == 1 ? "" : "s") visited")
        }
        for failure in summary.failures {
            parts.append("\(failure.destinationName): \(failure.message)")
        }
        guard !parts.isEmpty else {
            return "No project needed copying. Archived projects are never backed up."
        }
        return parts.joined(separator: ". ") + "."
    }
}

private extension String {
    func lowercasedFirst() -> String {
        guard let first else { return self }
        return first.lowercased() + dropFirst()
    }
}
