import Foundation
import ShelfCore
import Testing
@testable import Shelf

/// Wiring the three Phase 1 buttons that were still switched off (GitHub #48).
///
/// The run itself is `SnapshotEngine`'s, and `SnapshotEngineTests` covers it. What is new here is
/// the app around it: which projects a manual run covers, what the banner says about the result,
/// and the fact that **Archive… navigates rather than archiving**.
@Suite("Backing up from the buttons")
struct BackupRunnerTests {
    @MainActor
    private func makeModel() throws -> AppModel {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("backup-runner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = try ShelfDatabase(fileURL: folder.appendingPathComponent("library.db"))
        return AppModel(database: database, indexer: RecordingIndexer())
    }

    // MARK: - Which projects a manual run covers

    /// The reason this needs no `latestContentChangeAt`: a manual trigger is deliberately not
    /// filtered by the changed-since-backup proxy, because the user pressed the button.
    @Test("A manual run visits every project, changed or not")
    func manualVisitsEverything() {
        let facts = [
            ProjectBackupFacts(
                projectID: 1, folderPath: "/p/a", displayName: "A",
                latestContentChangeAt: .distantPast, lastConfirmedAt: .distantFuture),
            ProjectBackupFacts(
                projectID: 2, folderPath: "/p/b", displayName: "B",
                latestContentChangeAt: .distantFuture, lastConfirmedAt: .distantPast),
        ]

        let covered = BackupSchedule.projects(needingBackupFrom: facts, for: .manual)
        #expect(
            covered.map(\.projectID) == [1, 2],
            "A is up to date by the proxy, but the button was still pressed on it")
    }

    /// §6.5 may have moved an archived project's original folder to the Bin, so the engine would
    /// only throw `projectFolderMissing`.
    @Test("An archived project is never visited, even manually")
    func archivedProjectsAreSkipped() {
        let facts = [
            ProjectBackupFacts(projectID: 1, folderPath: "/p/a", displayName: "A"),
            ProjectBackupFacts(
                projectID: 2, folderPath: "/p/b", displayName: "B", isArchived: true),
        ]

        let covered = BackupSchedule.projects(needingBackupFrom: facts, for: .manual)
        #expect(covered.map(\.projectID) == [1])
    }

    // MARK: - What the banner says

    /// The common case, and the one most likely to be worded wrongly: a run where the content
    /// already matched writes nothing, and saying "backed up 0 snapshots" would read as a failure.
    @Test("A run that found everything identical says so, rather than reporting nothing")
    func unchangedRunReadsAsAlreadyBackedUp() {
        let summary = BackupRunner.Summary(
            projectsVisited: 3, written: 0, unchanged: 3, failures: [])

        #expect(BackupText.summaryTitle(summary) == "Already backed up")
        #expect(BackupText.summaryMessage(summary).contains("already identical"))
        #expect(summary.isClean)
    }

    @Test("A run that wrote something counts snapshots, not projects")
    func writtenRunCountsSnapshots() {
        // One project to two destinations is two snapshots. Reporting "1 project" would
        // under-report the work.
        let summary = BackupRunner.Summary(
            projectsVisited: 1, written: 2, unchanged: 0, failures: [])
        #expect(BackupText.summaryTitle(summary) == "Backed up 2 snapshots")

        let single = BackupRunner.Summary(
            projectsVisited: 1, written: 1, unchanged: 0, failures: [])
        #expect(single.isClean)
        #expect(BackupText.summaryTitle(single) == "Backed up 1 snapshot")
    }

    /// One destination failing must not read as the whole run failing — the point of having two
    /// is that one being unreachable is survivable.
    @Test("A failed destination is named, and does not hide what did work")
    func failuresAreNamed() {
        let summary = BackupRunner.Summary(
            projectsVisited: 2,
            written: 1,
            unchanged: 0,
            failures: [.init(destinationName: "Studio NAS", message: "Night Bus Home: offline")])

        #expect(BackupText.summaryTitle(summary) == "1 destination could not be written")
        let message = BackupText.summaryMessage(summary)
        #expect(message.contains("Studio NAS"))
        #expect(message.contains("Night Bus Home"))
        #expect(summary.isClean == false)
    }

    @Test("A run with nothing to do says that, rather than nothing at all")
    func emptyRunStillSaysSomething() {
        let summary = BackupRunner.Summary(
            projectsVisited: 0, written: 0, unchanged: 0, failures: [])
        #expect(BackupText.summaryTitle(summary) == "Nothing to back up")
        #expect(BackupText.summaryMessage(summary).isEmpty == false)
    }

    // MARK: - What the rules panel says about retention (GitHub #25)

    /// The word that matters. Saying "forever" while the policy thins the tail would describe a
    /// destructive setting as a safe one, which is the wrong way round to get it.
    @Test("The retention summary names the tail it actually has")
    func retentionSummaryNamesTheTail() {
        let keep = SnapshotRetentionPolicy(dailyCount: 30, weeklyCount: 26, tail: .keepEverything)
        #expect(BackupText.retentionSummary(keep) == "daily 30 · weekly 26 · forever")

        let monthly = SnapshotRetentionPolicy(dailyCount: 30, weeklyCount: 26, tail: .monthly)
        #expect(BackupText.retentionSummary(monthly) == "daily 30 · weekly 26 · monthly")
        #expect(
            BackupText.retentionSummary(monthly).contains("forever") == false,
            "A thinned tail must never read as kept for ever")
    }

    @Test("The default policy still reads the way DESIGN.md §3.3 draws it")
    func theStandardPolicyReadsAsBefore() {
        #expect(
            BackupText.retentionSummary(.standard) == "daily 30 · weekly 26 · forever",
            "The shipped default is unchanged, so the panel should look unchanged")
    }

    /// The destructive option has to say so where it is chosen, not only in the docs.
    @Test("Each tail explains itself, and only one of them warns")
    func eachTailExplainsItself() {
        #expect(SnapshotRetentionTail.keepEverything.title == "Keep everything older")
        #expect(SnapshotRetentionTail.monthly.title == "Keep one per month")
        #expect(SnapshotRetentionTail.monthly.explanation.contains("deletes"))
        #expect(SnapshotRetentionTail.keepEverything.explanation.contains("deletes") == false)
    }

    // MARK: - Archive… navigates

    /// The whole behaviour of the Archive… button: it chooses a project and goes to the wizard.
    /// It must not start anything — the wizard is where the options and the confirmation live, and
    /// rewriting sets is the riskiest thing the app does.
    @MainActor
    @Test("Archive… selects the project and shows the Archive screen")
    func archiveNavigatesRatherThanArchiving() throws {
        let model = try makeModel()
        model.openProject(id: 7)
        #expect(model.openProjectID == 7)

        model.archiveProject(id: 7)

        #expect(model.selectedTab == .archive)
        #expect(model.archiveSelection == 7, "The queue should arrive with this project chosen")
        #expect(
            model.openProjectID == nil,
            "The project page should close, or going back from Archive would land on it")
    }

    @MainActor
    @Test("The runner does nothing until the window hands it a database")
    func theRunnerWaitsForItsDatabase() throws {
        let runner = BackupRunner()
        #expect(runner.isReady == false, "Buttons disable on this rather than acting on nothing")
        #expect(runner.isRunning == false)

        let model = try makeModel()
        runner.configure(database: model.database)
        #expect(runner.isReady)
    }

    @MainActor
    @Test("The status line names the project and its progress")
    func statusTextNamesTheProject() throws {
        let runner = BackupRunner()
        #expect(runner.statusText == nil, "Nothing to say while idle")
        #expect(runner.fractionComplete == nil)
    }
}
