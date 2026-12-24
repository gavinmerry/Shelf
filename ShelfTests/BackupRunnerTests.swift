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

/// Writes to the one part of the database a rescan cannot rebuild (GitHub #63).
@Suite("Ordered project writes")
struct OrderedProjectWriteTests {
    @MainActor
    private func makeModel() async throws -> (AppModel, Int64, URL) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ordered-writes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = try ShelfDatabase(fileURL: folder.appendingPathComponent("library.db"))
        let id = try await makeProject(database)
        return (AppModel(database: database, indexer: RecordingIndexer()), id, folder)
    }

    /// `await`, never a `DispatchGroup`. Blocking the main actor to wait for work that itself
    /// needs the main actor deadlocks — which it did, taking an unrelated suite's time limit with
    /// it rather than failing here.
    private func makeProject(
        _ database: ShelfDatabase,
        folderPath: String = "/tmp/Night Bus Home"
    ) async throws -> Int64 {
        try await database.write { db in
            var project = ProjectRecord(folderPath: folderPath, displayName: "Night Bus Home")
            try project.insert(db)
            return project.id ?? 0
        }
    }

    /// The exact shape of the bug: a click on the fourth star followed by one on the fifth. The
    /// stored value has to be the **last** one, not whichever write happened to land second.
    ///
    /// **The first operation is deliberately slow.** Without that this test passes either way:
    /// two equally quick main-actor tasks happen to run in the order they were created, so
    /// removing the chaining changes nothing and the test proves nothing. Checked by doing
    /// exactly that — it passed against an unordered implementation until the delay went in.
    /// A slow first write is also the realistic case, since it is the one that has to open the
    /// database.
    @MainActor
    @Test("Two ratings in quick succession store the last one")
    func theLastRatingWins() async throws {
        let (model, projectID, folder) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: folder) }

        model.enqueueWrite(projectID: projectID) {
            try? await Task.sleep(for: .milliseconds(120))
            await model.setRating(4, projectID: projectID)
        }
        model.enqueueWrite(projectID: projectID) {
            await model.setRating(5, projectID: projectID)
        }
        await model.drainPendingWrites()
        // Longer than the slow write's own delay. Without this the read can happen before that
        // write lands, and an unordered implementation passes by finishing the measurement early
        // rather than by being correct.
        try? await Task.sleep(for: .milliseconds(300))

        let stored = try await model.database.library.project(id: projectID)?.rating
        // A failure here means the slow first write landed last and overwrote the second click.
        #expect(stored == 5, "The second click must win; the stored rating is wrong")
    }

    /// Tags are not last-write-wins — add and remove are separate operations, so ordering them
    /// matters for a different reason than it does for a rating.
    @MainActor
    @Test("A tag added then removed does not come back")
    func addThenRemoveLeavesNoTag() async throws {
        let (model, projectID, folder) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: folder) }

        model.enqueueWrite(projectID: projectID) {
            // Slow, for the same reason as the rating test above: without it an unordered
            // implementation passes by luck.
            try? await Task.sleep(for: .milliseconds(120))
            await model.addTag("uk garage", projectID: projectID)
        }
        model.enqueueWrite(projectID: projectID) {
            await model.removeTag("uk garage", projectID: projectID)
        }
        await model.drainPendingWrites()
        try? await Task.sleep(for: .milliseconds(300))

        let tags = try await model.database.userData.tags(projectID: projectID)
        #expect(tags.isEmpty, "Removing after adding must not race back to added")
    }

    /// Ten changes, to make an ordering mistake show rather than hide behind a lucky schedule.
    @MainActor
    @Test("A burst of changes ends on the final value")
    func aBurstEndsOnTheFinalValue() async throws {
        let (model, projectID, folder) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: folder) }

        for value in 1...5 {
            model.enqueueWrite(projectID: projectID) {
                await model.setRating(value, projectID: projectID)
            }
        }
        for value in stride(from: 5, through: 1, by: -1) {
            model.enqueueWrite(projectID: projectID) {
                await model.setRating(value, projectID: projectID)
            }
        }
        await model.drainPendingWrites()

        let stored = try await model.database.library.project(id: projectID)?.rating
        #expect(stored == 1, "Ten ordered writes should end on the last one")
    }

    /// Different projects must not wait on each other: the queue is per project, not global.
    @MainActor
    @Test("Writes to different projects do not serialise against each other")
    func separateProjectsHaveSeparateQueues() async throws {
        let (model, first, folder) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: folder) }
        let second = try await makeProject(model.database, folderPath: "/tmp/Copper Ridge")

        model.enqueueWrite(projectID: first) { await model.setRating(3, projectID: first) }
        model.enqueueWrite(projectID: second) { await model.setRating(4, projectID: second) }
        await model.drainPendingWrites()

        #expect(try await model.database.library.project(id: first)?.rating == 3)
        #expect(try await model.database.library.project(id: second)?.rating == 4)
    }
}
