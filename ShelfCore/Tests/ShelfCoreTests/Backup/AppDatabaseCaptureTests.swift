import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Capturing the app database for a backup run")
struct AppDatabaseCaptureTests {
    // MARK: - Scratch world

    /// A throwaway database plus a throwaway folder for the copies to land in. The injected
    /// temporary root is the guarantee that nothing here goes near the real
    /// `~/Library/Application Support/Shelf`.
    private func withCapture<T: Sendable>(
        _ body: @Sendable (ShelfDatabase, AppDatabaseCapture, URL) async throws -> T
    ) async throws -> T {
        try await withTempDatabase { database in
            let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("shelf-db-capture-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let capture = AppDatabaseCapture(database: database, temporaryRoot: root)
            return try await body(database, capture, root)
        }
    }

    /// Reads a copy the way the assertions here have to: a throwaway read-only connection, which
    /// cannot itself create the `-wal`/`-shm` files the assertions deny. Opening the copy as a
    /// `ShelfDatabase` would create them, so a test that did that first and asserted afterwards
    /// would pass for the wrong reason.
    private func readOnly<T>(_ url: URL, _ body: (Database) throws -> T) throws -> T {
        var configuration = Configuration()
        configuration.readonly = true
        let connection = try DatabaseQueue(path: url.path, configuration: configuration)
        defer { try? connection.close() }
        return try connection.read(body)
    }

    private func notes(in copy: URL, projectID: Int64) throws -> String? {
        try readOnly(copy) { db in
            try String.fetchOne(db, sql: "SELECT notes FROM project WHERE id = ?", arguments: [projectID])
        }
    }

    private func sidecars(beside copy: URL) -> [String] {
        AppDatabaseCapture.sidecarSuffixes.filter { suffix in
            FileManager.default.fileExists(atPath: copy.path + suffix)
        }
    }

    @discardableResult
    private func writeUserData(
        _ database: ShelfDatabase,
        notes: String = "swap the sub on the second drop",
        tag: String = "ukg"
    ) async throws -> Int64 {
        let projectID = try await makeProject(database)
        try await database.userData.setNotes(notes, projectID: projectID)
        try await database.userData.addTag(tag, projectID: projectID)
        return projectID
    }

    // MARK: - One self-contained file

    /// The assertion the whole unit exists for, and it has to come before anything opens the copy
    /// as a `ShelfDatabase`.
    @Test func theCopyIsOneWholeDatabaseWithNoSidecars() async throws {
        try await withCapture { database, capture, _ in
            try await writeUserData(database)

            let copy = try await capture.capture()

            #expect(sidecars(beside: copy.fileURL).isEmpty, "sidecars: \(sidecars(beside: copy.fileURL))")
            let check = try readOnly(copy.fileURL) { db in
                try String.fetchOne(db, sql: "PRAGMA integrity_check")
            }
            #expect(check == "ok")
            // A WAL-marked file is not readable without its `-wal`, so this is the other half of
            // the same claim: the copy is a rollback-journal database that stands alone.
            let mode = try readOnly(copy.fileURL) { db in
                try String.fetchOne(db, sql: "PRAGMA journal_mode")
            }
            #expect(mode != "wal")
            copy.discard()
        }
    }

    @Test func theReportedSizeIsTheFileOnDisk() async throws {
        try await withCapture { database, capture, _ in
            try await writeUserData(database)

            let copy = try await capture.capture()

            let onDisk = (try FileManager.default
                .attributesOfItem(atPath: copy.fileURL.path)[.size] as? NSNumber)?.int64Value
            #expect(copy.size == onDisk)
            #expect(copy.size > 0)
            copy.discard()
        }
    }

    /// Principle 2: the copy goes where the caller said and nowhere else.
    @Test func theCopyLandsUnderTheInjectedTemporaryRoot() async throws {
        try await withCapture { database, capture, root in
            let copy = try await capture.capture()

            #expect(copy.fileURL.path.hasPrefix(root.path + "/"))
            #expect(copy.folderURL.lastPathComponent
                .hasPrefix(AppDatabaseCapture.temporaryFolderPrefix))
            #expect(copy.fileURL.lastPathComponent == database.fileURL.lastPathComponent)
            copy.discard()
        }
    }

    // MARK: - The WAL trap

    /// The actual bug. The write lands in `library.db-wal` and stays there until a checkpoint, so
    /// a backup that copied `library.db` alone would store a database with no note in it — the same
    /// staleness that once produced a confident but wrong "the cache is empty" reading.
    @Test func aCommitStillSittingInTheWALIsInTheCopy() async throws {
        try await withCapture { database, capture, root in
            let projectID = try await writeUserData(database, notes: "retune the bass on the drop")
            // Deliberately no `checkpoint()`: the point is that the capture does not need one.

            let copy = try await capture.capture()

            #expect(try notes(in: copy.fileURL, projectID: projectID) == "retune the bass on the drop")

            // The control: copying the main file on its own does not get the note. Phrased as
            // "not the note" rather than a specific failure because SQLite may either refuse to
            // open a WAL-marked file with no `-wal` beside it or read it as an older state —
            // both are the bug, and neither is something to store in a backup.
            let naive = root.appendingPathComponent("naive-library.db", isDirectory: false)
            try FileManager.default.copyItem(at: database.fileURL, to: naive)
            let stale = try? notes(in: naive, projectID: projectID)
            #expect(stale != "retune the bass on the drop")
            copy.discard()
        }
    }

    /// A copy made after a checkpoint has to be just as complete — the capture must not depend on
    /// where the data happened to be.
    @Test func aCheckpointBeforeTheCaptureChangesNothing() async throws {
        try await withCapture { database, capture, _ in
            let projectID = try await writeUserData(database, notes: "checkpointed")
            try await database.checkpoint()

            let copy = try await capture.capture()

            #expect(sidecars(beside: copy.fileURL).isEmpty)
            #expect(try notes(in: copy.fileURL, projectID: projectID) == "checkpointed")
            copy.discard()
        }
    }

    // MARK: - What the copy is good for

    /// Notes, tags, ratings and to-dos exist nowhere else (DESIGN.md §5), so the copy has to come
    /// back as a working database, not just a file that passes a checksum.
    ///
    /// This opens the copy as a WAL pool, which creates the sidecars the assertions above deny, so
    /// it works on a capture of its own.
    @Test func theCopyOpensAsAShelfDatabaseWithTheUserDataIntact() async throws {
        try await withCapture { database, capture, _ in
            let projectID = try await writeUserData(
                database, notes: "vocal needs a de-esser", tag: "garage")
            try await database.userData.setRating(4, projectID: projectID)
            try await database.userData.addTodo("bounce a reference", projectID: projectID)

            let copy = try await capture.capture()

            let restored = try ShelfDatabase(fileURL: copy.fileURL)
            let userData = try await restored.userData.userData(projectID: projectID)
            #expect(userData?.notes == "vocal needs a de-esser")
            #expect(userData?.tags == ["garage"])
            #expect(userData?.rating == 4)
            #expect(userData?.todos.map(\.text) == ["bounce a reference"])
            let restoredMigrations = try await restored.appliedMigrations()
            let originalMigrations = try await database.appliedMigrations()
            #expect(restoredMigrations == originalMigrations)
            copy.discard()
        }
    }

    // MARK: - Two runs

    @Test func capturingTwiceGivesTwoIndependentFiles() async throws {
        try await withCapture { database, capture, _ in
            let projectID = try await writeUserData(database, notes: "first")

            let first = try await capture.capture()
            try await database.userData.setNotes("second", projectID: projectID)
            let second = try await capture.capture()

            #expect(first.fileURL != second.fileURL)
            #expect(first.folderURL != second.folderURL)
            #expect(try notes(in: first.fileURL, projectID: projectID) == "first")
            #expect(try notes(in: second.fileURL, projectID: projectID) == "second")

            // Discarding one run's copy must not take the other's with it.
            first.discard()
            #expect(!FileManager.default.fileExists(atPath: first.folderURL.path))
            #expect(FileManager.default.fileExists(atPath: second.fileURL.path))
            second.discard()
            #expect(!FileManager.default.fileExists(atPath: second.folderURL.path))
        }
    }

    // MARK: - The verification itself

    /// Without this, the sidecar check in `verify` could be deleted and every test above would
    /// still pass, since a good copy has no sidecars to find.
    @Test func verifyRefusesACopyWithAWALBesideIt() async throws {
        try await withCapture { database, capture, _ in
            try await writeUserData(database)
            let copy = try await capture.capture()
            let sidecar = URL(fileURLWithPath: copy.fileURL.path + "-wal")
            try Data().write(to: sidecar)

            #expect(throws: AppDatabaseCaptureError.sidecarPresent(path: sidecar.path)) {
                try AppDatabaseCapture.verify(copy.fileURL, fileManager: FileManager())
            }
            copy.discard()
        }
    }

    @Test func verifyRefusesSomethingThatIsNotADatabase() async throws {
        try await withCapture { _, _, root in
            let notADatabase = root.appendingPathComponent("rubbish.db", isDirectory: false)
            try Data("not a database at all".utf8).write(to: notADatabase)

            #expect(throws: (any Error).self) {
                try AppDatabaseCapture.verify(notADatabase, fileManager: FileManager())
            }
        }
    }
}
