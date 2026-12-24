import Foundation
import ShelfCore
import Testing
@testable import Shelf

/// The Library's BACKUP column, which was an em-dash and a "Backups arrive in Phase 2" tooltip
/// until the facts behind it existed (GitHub #59).
///
/// The decision is `BackupChangeState`'s, in ShelfCore, and tested there. What is tested here is
/// the wording, and the one thing the column adds: "not worked out yet" and "never backed up" must
/// not look the same, because they mean opposite things.
@Suite("Backup column")
struct BackupColumnTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func facts(
        changedAt: Date? = nil,
        confirmedAt: Date? = nil,
        archived: Bool = false
    ) -> ProjectBackupFacts {
        ProjectBackupFacts(
            projectID: 1,
            folderPath: "/tmp/Night Bus Home",
            displayName: "Night Bus Home",
            latestContentChangeAt: changedAt,
            lastConfirmedAt: confirmedAt,
            isArchived: archived)
    }

    @Test("Says Never when nothing has ever held it")
    func saysNever() {
        let state = facts(changedAt: now).changeState

        #expect(BackupText.backupColumn(state, now: now) == "Never")
        #expect(BackupText.backupColumnHelp(state).contains("ever been confirmed"))
    }

    @Test("Says changed when it was saved after the backup")
    func saysChanged() {
        let state = facts(
            changedAt: now.addingTimeInterval(600),
            confirmedAt: now).changeState

        #expect(BackupText.backupColumn(state, now: now) == "Changed since backup")
    }

    /// A confirmed backup is shown as a time, in the same wording as the Backups timeline — a
    /// second format for the same fact would read as a second fact.
    @Test("Shows a time when it is current")
    func showsATime() {
        let state = facts(
            changedAt: now.addingTimeInterval(-600),
            confirmedAt: now).changeState

        #expect(BackupText.backupColumn(state, now: now) == BackupText.timelineStamp(now, now: now))
        #expect(BackupText.backupColumn(state, now: now) != "Never")
        #expect(BackupText.backupColumn(state, now: now) != "Changed since backup")
    }

    /// Archived projects are not a problem to report: §6.5 may have moved the folder to the Bin,
    /// so there is nothing to back up. A dash, and a tooltip that says why — not a red badge.
    @Test("Says nothing about an archived project")
    func saysNothingWhenArchived() {
        let state = facts(changedAt: now, archived: true).changeState

        #expect(BackupText.backupColumn(state, now: now) == ShelfGlyph.emDash)
        #expect(BackupText.backupColumnHelp(state).contains("Archived"))
        #expect(!state.needsBackup, "An archived project must not be counted as needing a backup")
    }

    /// The case the column adds on its own: before the first read there are no facts, and a dash
    /// is the honest answer. Showing "Never" would flash red over a fully backed-up library on
    /// every launch — the false alarm principle 7 exists to prevent.
    @MainActor
    @Test("Has no facts before the first reload, and does not say Never")
    func saysNothingBeforeTheFirstRead() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-backup-column-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = try ShelfDatabase(fileURL: folder.appendingPathComponent("library.db"))
        let model = AppModel.preview(database: database)

        #expect(model.backupState(projectID: 1) == nil)
        #expect(model.changedProjectCount == nil, "And the button reads plain \"Back up\"")
    }

    /// A project with a confirmation but no recorded change time falls to `changed`, not to
    /// `backedUp`: with no evidence either way, the answer that costs a walk beats the one that
    /// quietly skips a project for ever. Its tooltip has to say so rather than claim a save.
    @Test("Explains a project the scan knows no times for")
    func explainsAnUnscannedProject() {
        let state = facts(changedAt: nil, confirmedAt: now).changeState

        #expect(state == .changed(at: nil))
        #expect(BackupText.backupColumn(state, now: now) == "Changed since backup")
        #expect(
            BackupText.backupColumnHelp(state).contains("no change times"),
            "Not \"has been saved since\", which would be a claim the scan cannot support")
    }
}
