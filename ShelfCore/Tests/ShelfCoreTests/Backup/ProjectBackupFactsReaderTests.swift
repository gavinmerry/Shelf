import Foundation
import Testing
@testable import ShelfCore

/// Assembling the facts "changed since backup" is answered from (GitHub #59).
///
/// `BackupSchedule` has defined the rule since Phase 2 and documented both its inputs as "already
/// in the database after a Phase 1 scan" — and nothing read them out. So the tests here are about
/// the two queries being right, and about the join: a fact assembled from the wrong column is
/// indistinguishable from one assembled correctly until a project is actually judged by it.
@Suite("Project backup facts")
struct ProjectBackupFactsReaderTests {
    private let epoch = Date(timeIntervalSince1970: 1_700_000_000)

    private func at(_ offset: TimeInterval) -> Date { epoch.addingTimeInterval(offset) }

    // MARK: - The content half

    /// The newest of everything, across both tables. A project whose newest *set* is old but whose
    /// newest *bounce* is new has changed, and vice versa.
    @Test("Takes the newest of the sets and the bounces")
    func takesTheNewestOfBoth() async throws {
        try await withTempDatabase { database in
            let project = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Night Bus Home",
                displayName: "Night Bus Home",
                sets: [SetScanInput(setFile: SetFileRecord(
                    path: "/tmp/Night Bus Home/set.als",
                    mtime: self.at(100).timeIntervalSince1970))],
                bounces: [BounceRecord(
                    path: "/tmp/Night Bus Home/mix v1.wav",
                    size: 1,
                    mtime: self.at(500).timeIntervalSince1970)]))

            let changes = try await database.library.latestContentChanges()

            #expect(changes[project]?.timeIntervalSince1970 == self.at(500).timeIntervalSince1970)
        }
    }

    @Test("Takes the set when the set is the newer one")
    func takesTheSetWhenItIsNewer() async throws {
        try await withTempDatabase { database in
            let project = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Night Bus Home",
                displayName: "Night Bus Home",
                sets: [SetScanInput(setFile: SetFileRecord(
                    path: "/tmp/Night Bus Home/set.als",
                    mtime: self.at(900).timeIntervalSince1970))],
                bounces: [BounceRecord(
                    path: "/tmp/Night Bus Home/mix v1.wav",
                    size: 1,
                    mtime: self.at(200).timeIntervalSince1970)]))

            let changes = try await database.library.latestContentChanges()

            #expect(changes[project]?.timeIntervalSince1970 == self.at(900).timeIntervalSince1970)
        }
    }

    /// `Backup/` sets count. A snapshot covers that folder, so a change in it is a change the
    /// backup would carry — and the issue is explicit that filtering `is_backup` here would have
    /// the column claim bytes were backed up when they were not.
    @Test("Counts Live's own auto-backups")
    func countsBackupSets() async throws {
        try await withTempDatabase { database in
            let project = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Night Bus Home",
                displayName: "Night Bus Home",
                sets: [
                    SetScanInput(setFile: SetFileRecord(
                        path: "/tmp/Night Bus Home/set.als",
                        mtime: self.at(100).timeIntervalSince1970)),
                    SetScanInput(setFile: SetFileRecord(
                        path: "/tmp/Night Bus Home/Backup/set [2026-11-02].als",
                        isBackup: true,
                        mtime: self.at(800).timeIntervalSince1970)),
                ]))

            let changes = try await database.library.latestContentChanges()

            #expect(
                changes[project]?.timeIntervalSince1970 == self.at(800).timeIntervalSince1970,
                "An auto-backup is inside the folder the snapshot copies")
        }
    }

    /// Each project gets its own answer; one busy project must not make the rest look changed.
    @Test("Answers per project, in one read")
    func answersPerProject() async throws {
        try await withTempDatabase { database in
            let quiet = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Quiet",
                displayName: "Quiet",
                sets: [SetScanInput(setFile: SetFileRecord(
                    path: "/tmp/Quiet/set.als", mtime: self.at(10).timeIntervalSince1970))]))
            let busy = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Busy",
                displayName: "Busy",
                sets: [SetScanInput(setFile: SetFileRecord(
                    path: "/tmp/Busy/set.als", mtime: self.at(9_000).timeIntervalSince1970))]))

            let changes = try await database.library.latestContentChanges()

            #expect(changes[quiet]?.timeIntervalSince1970 == self.at(10).timeIntervalSince1970)
            #expect(changes[busy]?.timeIntervalSince1970 == self.at(9_000).timeIntervalSince1970)
        }
    }

    /// Absent, not zero. A project with nothing in it has no content date, which
    /// `ProjectBackupFacts` reads as "nothing known" — and 1970 would read as "ancient and
    /// therefore unchanged", which is the opposite.
    @Test("Leaves out a project with nothing recorded")
    func omitsAnEmptyProject() async throws {
        try await withTempDatabase { database in
            let project = try await makeProject(database, folderPath: "/tmp/Empty", displayName: "Empty")

            let changes = try await database.library.latestContentChanges()

            #expect(changes[project] == nil)
        }
    }

    // MARK: - The confirmation half

    /// The whole reason the coalesce is that way round: a run that changes nothing writes no new
    /// row and records "still identical, checked just now" by stamping `verified_at`. Read
    /// `created_at` instead and such a project latches at "Changed since backup" for ever.
    @Test("Prefers verified_at over created_at")
    func prefersVerifiedAt() async throws {
        try await withTempDatabase { database in
            let destination = try await self.makeDestination(database)
            let backupID = try await self.makeIdentity(database, folderPath: "/tmp/Night Bus Home")
            _ = try await database.snapshots.record(self.snapshot(
                backupID: backupID,
                destinationID: destination,
                createdAt: self.at(100),
                verifiedAt: self.at(900),
                manifestPath: "a.json"))

            let confirmations = try await database.snapshots.latestConfirmations()

            #expect(confirmations[backupID] == self.at(900))
        }
    }

    @Test("Falls back to created_at when nothing was verified")
    func fallsBackToCreatedAt() async throws {
        try await withTempDatabase { database in
            let destination = try await self.makeDestination(database)
            let backupID = try await self.makeIdentity(database, folderPath: "/tmp/Night Bus Home")
            _ = try await database.snapshots.record(self.snapshot(
                backupID: backupID,
                destinationID: destination,
                createdAt: self.at(100),
                verifiedAt: nil,
                manifestPath: "a.json"))

            let confirmations = try await database.snapshots.latestConfirmations()

            #expect(confirmations[backupID] == self.at(100))
        }
    }

    /// The newest across destinations, not the oldest. Taking the oldest would mark a project
    /// changed whenever any one destination lagged — including ones that are unplugged — so
    /// "Back up N changed" would count projects already safe on the main drive.
    @Test("Takes the newest confirmation across destinations")
    func takesTheNewestAcrossDestinations() async throws {
        try await withTempDatabase { database in
            let nas = try await self.makeDestination(database, path: "/Volumes/NAS")
            let cloud = try await self.makeDestination(database, path: "/Users/me/Cloud")
            let backupID = try await self.makeIdentity(database, folderPath: "/tmp/Night Bus Home")
            _ = try await database.snapshots.record(self.snapshot(
                backupID: backupID, destinationID: nas,
                createdAt: self.at(100), verifiedAt: nil, manifestPath: "nas.json"))
            _ = try await database.snapshots.record(self.snapshot(
                backupID: backupID, destinationID: cloud,
                createdAt: self.at(700), verifiedAt: nil, manifestPath: "cloud.json"))

            let confirmations = try await database.snapshots.latestConfirmations()

            #expect(confirmations[backupID] == self.at(700))
        }
    }

    /// The dates are `.datetime` columns, which GRDB writes as fixed-width
    /// `YYYY-MM-DD HH:MM:SS.SSS`, so SQLite's `MAX` over them is chronological rather than merely
    /// lexicographic-by-luck. Pinned across a year boundary, where a careless format would sort
    /// wrong, and against `ProjectBackupFacts.lastConfirmed` so the SQL and the Swift definition
    /// cannot drift.
    @Test("Agrees with lastConfirmed, including across a year boundary")
    func latestConfirmationsAgreeWithLastConfirmed() async throws {
        try await withTempDatabase { database in
            let destination = try await self.makeDestination(database)
            let backupID = try await self.makeIdentity(database, folderPath: "/tmp/Night Bus Home")
            let december = ISO8601DateFormatter().date(from: "2026-12-31T23:30:00Z")!
            let january = ISO8601DateFormatter().date(from: "2027-01-01T00:30:00Z")!
            let older = try await database.snapshots.record(self.snapshot(
                backupID: backupID, destinationID: destination,
                createdAt: december, verifiedAt: nil, manifestPath: "dec.json"))
            let newer = try await database.snapshots.record(self.snapshot(
                backupID: backupID, destinationID: destination,
                createdAt: january, verifiedAt: nil, manifestPath: "jan.json"))

            let confirmations = try await database.snapshots.latestConfirmations()

            #expect(confirmations[backupID] == ProjectBackupFacts.lastConfirmed(newer))
            #expect(confirmations[backupID] != ProjectBackupFacts.lastConfirmed(older))
        }
    }

    @Test("Has nothing to say about a project that was never backed up")
    func saysNothingWithoutASnapshot() async throws {
        try await withTempDatabase { database in
            let backupID = try await self.makeIdentity(database, folderPath: "/tmp/Night Bus Home")

            #expect(try await database.snapshots.latestConfirmations()[backupID] == nil)
        }
    }

    // MARK: - The join

    /// A project reaches its own backup history through `project_backup_identity`, keyed by folder
    /// path — not by `project.id`, which the scan re-mints whenever a folder moves.
    @Test("Joins a project to its backup history through the identity")
    func joinsThroughTheIdentity() {
        let facts = ProjectBackupFactsReader.assemble(
            summaries: [summary(id: 7, folderPath: "/tmp/Night Bus Home", name: "Night Bus Home")],
            latestContentChanges: [7: at(100)],
            latestConfirmations: ["backup-abc": at(900)],
            identitiesByFolderPath: [
                "/tmp/Night Bus Home": ProjectBackupIdentity(
                    backupID: "backup-abc",
                    folderPath: "/tmp/Night Bus Home",
                    displayName: "Night Bus Home"),
            ])

        #expect(facts.count == 1)
        #expect(facts[0].projectID == 7)
        #expect(facts[0].folderPath == "/tmp/Night Bus Home")
        #expect(facts[0].displayName == "Night Bus Home")
        #expect(facts[0].latestContentChangeAt == at(100))
        #expect(facts[0].lastConfirmedAt == at(900))
    }

    /// Never backed up: no identity, so no confirmation. The "Never" (red) state in §3.1.
    @Test("A project with no identity has never been confirmed")
    func noIdentityMeansNeverConfirmed() {
        let facts = ProjectBackupFactsReader.assemble(
            summaries: [summary(id: 7, folderPath: "/tmp/Night Bus Home", name: "Night Bus Home")],
            latestContentChanges: [7: at(100)],
            latestConfirmations: ["backup-abc": at(900)],
            identitiesByFolderPath: [:])

        #expect(facts[0].lastConfirmedAt == nil)
        #expect(facts[0].latestContentChangeAt == at(100), "Which is still known, and still shown")
    }

    /// A confirmation belonging to a *different* project must not be handed to this one. The
    /// obvious bug if the join went through the wrong key.
    @Test("Does not borrow another project's confirmation")
    func doesNotBorrowAConfirmation() {
        let facts = ProjectBackupFactsReader.assemble(
            summaries: [
                summary(id: 7, folderPath: "/tmp/Night Bus Home", name: "Night Bus Home"),
                summary(id: 8, folderPath: "/tmp/Quiet", name: "Quiet"),
            ],
            latestContentChanges: [7: at(100), 8: at(100)],
            latestConfirmations: ["backup-abc": at(900)],
            identitiesByFolderPath: [
                "/tmp/Night Bus Home": ProjectBackupIdentity(
                    backupID: "backup-abc",
                    folderPath: "/tmp/Night Bus Home",
                    displayName: "Night Bus Home"),
            ])

        #expect(facts[0].lastConfirmedAt == at(900))
        #expect(facts[1].lastConfirmedAt == nil, "Quiet has no identity and no history")
    }

    /// The join normalises because `adoptIdentity` stores `PathKey.normalise`d paths while
    /// `LibraryStore.save` stores the path as given. A project recorded with a trailing slash
    /// would otherwise find no identity and read "never backed up" for ever.
    ///
    /// Not Unicode form, which needed no help: Swift compares and hashes strings by canonical
    /// equivalence, so the decomposed spelling finds a key stored composed with or without
    /// normalising. Asserted here so nobody adds a `precomposedStringWithCanonicalMapping` to this
    /// path believing it is load-bearing — it is, but in SQLite, where `=` is byte-wise, not in a
    /// Swift dictionary.
    @Test("Needs no help with Unicode form")
    func swiftAlreadyHandlesUnicodeForm() {
        let decomposed = "/tmp/Cafe\u{301} Sessions"
        let composed = "/tmp/Café Sessions"
        #expect(
            Array(decomposed.utf8) != Array(composed.utf8),
            "The two spellings must really differ as bytes, or this proves nothing")

        let facts = ProjectBackupFactsReader.assemble(
            summaries: [summary(id: 7, folderPath: decomposed, name: "Café Sessions")],
            latestContentChanges: [:],
            latestConfirmations: ["backup-abc": at(900)],
            identitiesByFolderPath: [
                composed: ProjectBackupIdentity(
                    backupID: "backup-abc",
                    folderPath: composed,
                    displayName: "Café Sessions"),
            ])

        #expect(facts[0].lastConfirmedAt == at(900))
    }

    /// And a trailing slash, the other half of what `normalise` does.
    @Test("Joins across a trailing slash")
    func joinsAcrossATrailingSlash() {
        let facts = ProjectBackupFactsReader.assemble(
            summaries: [summary(id: 7, folderPath: "/tmp/Night Bus Home/", name: "Night Bus Home")],
            latestContentChanges: [:],
            latestConfirmations: ["backup-abc": at(900)],
            identitiesByFolderPath: [
                "/tmp/Night Bus Home": ProjectBackupIdentity(
                    backupID: "backup-abc",
                    folderPath: "/tmp/Night Bus Home",
                    displayName: "Night Bus Home"),
            ])

        #expect(facts[0].lastConfirmedAt == at(900))
    }

    /// Both halves of "archived" count: `archived` is "the folder was moved to the Bin", the
    /// status is "the user called it finished and filed". Either way there is nothing in the
    /// project folder left to back up (DESIGN.md §6.5).
    @Test("Reports archived either way round")
    func reportsArchivedBothWays() {
        var byFlag = summary(id: 7, folderPath: "/tmp/A", name: "A")
        byFlag.project.archived = true
        var byStatus = summary(id: 8, folderPath: "/tmp/B", name: "B")
        byStatus.project.status = .archived
        let live = summary(id: 9, folderPath: "/tmp/C", name: "C")

        let facts = ProjectBackupFactsReader.assemble(
            summaries: [byFlag, byStatus, live],
            latestContentChanges: [:],
            latestConfirmations: [:],
            identitiesByFolderPath: [:])

        #expect(facts[0].isArchived)
        #expect(facts[1].isArchived)
        #expect(!facts[2].isArchived)
    }

    // MARK: - End to end

    /// The payoff, and the only test here that proves the facts are *useful*: a project saved
    /// after its last backup has to come out of `BackupSchedule` as changed, and one saved before
    /// it has to not. Everything above could be right while the two halves were swapped.
    @Test("Feeds BackupSchedule the right answer")
    func feedsTheSchedule() async throws {
        try await withTempDatabase { database in
            let destination = try await self.makeDestination(database)

            // Backed up at +900, then saved at +1_500: changed.
            let stale = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Stale",
                displayName: "Stale",
                sets: [SetScanInput(setFile: SetFileRecord(
                    path: "/tmp/Stale/set.als",
                    mtime: self.at(1_500).timeIntervalSince1970))]))
            let staleBackup = try await self.makeIdentity(database, folderPath: "/tmp/Stale")
            _ = try await database.snapshots.record(self.snapshot(
                backupID: staleBackup, destinationID: destination,
                createdAt: self.at(900), verifiedAt: nil, manifestPath: "stale.json"))

            // Saved at +100, backed up at +900: current.
            let current = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Current",
                displayName: "Current",
                sets: [SetScanInput(setFile: SetFileRecord(
                    path: "/tmp/Current/set.als",
                    mtime: self.at(100).timeIntervalSince1970))]))
            let currentBackup = try await self.makeIdentity(database, folderPath: "/tmp/Current")
            _ = try await database.snapshots.record(self.snapshot(
                backupID: currentBackup, destinationID: destination,
                createdAt: self.at(900), verifiedAt: nil, manifestPath: "current.json"))

            let facts = try await ProjectBackupFactsReader(database: database).facts()
            let changed = facts.filter { $0.needsBackup }

            #expect(facts.count == 2)
            #expect(changed.map(\.projectID) == [stale], "Only the one saved after its backup")
            #expect(changed.first?.displayName == "Stale")
            // Carried so a run can start straight from the answer.
            #expect(changed.first?.folderPath == "/tmp/Stale")
            _ = current
        }
    }

    /// A project that has never been backed up is changed by definition — there is nothing
    /// anywhere holding its bytes.
    @Test("A project never backed up comes out as changed")
    func neverBackedUpIsChanged() async throws {
        try await withTempDatabase { database in
            _ = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Fresh",
                displayName: "Fresh",
                sets: [SetScanInput(setFile: SetFileRecord(
                    path: "/tmp/Fresh/set.als",
                    mtime: self.at(100).timeIntervalSince1970))]))

            let facts = try await ProjectBackupFactsReader(database: database).facts()

            #expect(facts.count == 1)
            #expect(facts[0].lastConfirmedAt == nil)
            #expect(facts[0].needsBackup)
        }
    }

    // MARK: - Helpers

    private func summary(id: Int64, folderPath: String, name: String) -> LibraryStore.ProjectSummary {
        LibraryStore.ProjectSummary(
            project: ProjectRecord(id: id, folderPath: folderPath, displayName: name))
    }

    private func makeDestination(
        _ database: ShelfDatabase,
        path: String = "/Volumes/Backups"
    ) async throws -> Int64 {
        let record = try await database.destinations.add(
            kind: .external, name: "Backups", path: path)
        return try #require(record.id)
    }

    private func makeIdentity(
        _ database: ShelfDatabase,
        folderPath: String
    ) async throws -> String {
        try await database.snapshots.adoptIdentity(
            folderPath: folderPath,
            displayName: (folderPath as NSString).lastPathComponent).backupID
    }

    private func snapshot(
        backupID: String,
        destinationID: Int64,
        createdAt: Date,
        verifiedAt: Date?,
        manifestPath: String
    ) -> SnapshotRecord {
        SnapshotRecord(
            backupID: backupID,
            destinationID: destinationID,
            createdAt: createdAt,
            manifestPath: manifestPath,
            fileCount: 1,
            bytesTotal: 1,
            bytesAdded: 1,
            contentDigest: "digest-\(manifestPath)",
            verifiedAt: verifiedAt)
    }
}
