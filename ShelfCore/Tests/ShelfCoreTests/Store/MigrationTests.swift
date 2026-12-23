import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Schema migrations")
struct MigrationTests {
    @Test func appliesFromEmpty() async throws {
        try await withTempDatabase { database in
            #expect(try await database.appliedMigrations() == ShelfSchema.migrationNames)
            let tables = try await database.read { db in
                try String.fetchAll(
                    db,
                    sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
            }
            for expected in [
                "library_folder", "project", "tag", "todo", "set_file", "sample_ref",
                "plugin_use", "installed_plugin", "bounce", "settings",
                "destination",
                "project_backup_identity", "snapshot", "file_hash_cache", "save_log", "archive", "archive_copy", "note_pin", "soundcloud_upload",
            ] {
                #expect(tables.contains(expected), "missing table \(expected)")
            }
        }
    }

    /// This test used to list the tables no migration had built yet, shrinking as each phase
    /// landed. Every table DESIGN.md §9 names now exists, so it asserts the whole of §9 instead —
    /// which is the thing actually worth pinning: a table quietly dropped from a migration during
    /// a refactor would otherwise only surface when something tried to read it.
    @Test func everyTableTheSpecNamesExists() async throws {
        try await withTempDatabase { database in
            let tables = try await database.read { db in
                try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
            }
            for named in [
                "library_folder", "project", "tag", "todo", "set_file", "save_log", "sample_ref",
                "plugin_use", "installed_plugin", "bounce", "note_pin", "destination",
                "project_backup_identity", "snapshot", "file_hash_cache", "archive",
                "archive_copy", "soundcloud_upload", "settings",
            ] {
                #expect(tables.contains(named), "DESIGN.md §9 names \(named) and it is not there")
            }
        }
    }

    /// The whole point of `project_backup_identity`: a project row can come and go, and the
    /// snapshot history has to survive it (DESIGN.md §5).
    @Test func deletingAProjectLeavesItsBackupHistoryIntact() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database, folderPath: "/tmp/Night Bus Home")
            let destination = try await database.destinations.add(
                kind: .external, name: "T7", path: "/Volumes/T7")
            let identity = try await database.snapshots.adoptIdentity(
                folderPath: "/tmp/Night Bus Home",
                displayName: "Night Bus Home",
                makeID: { "fixed-id" })
            try await database.snapshots.record(
                SnapshotRecord(
                    backupID: identity.backupID,
                    destinationID: try #require(destination.id),
                    manifestPath: "snapshots/fixed-id/20261223T000000Z.json",
                    contentDigest: "abc"))

            try await database.library.deleteProject(id: projectID)

            #expect(try await database.snapshots.identity(backupID: "fixed-id") != nil)
            #expect(try await database.snapshots.snapshots(backupID: "fixed-id").count == 1)
        }
    }

    /// A removed destination is only soft-deleted, so `snapshot.destination_id` keeps resolving.
    @Test func removingADestinationDoesNotStrandItsSnapshots() async throws {
        try await withTempDatabase { database in
            let destination = try await database.destinations.add(
                kind: .network, name: "NAS", path: "/Volumes/NAS")
            let destinationID = try #require(destination.id)
            let identity = try await database.snapshots.adoptIdentity(
                folderPath: "/tmp/P", displayName: "P", makeID: { "p" })
            try await database.snapshots.record(
                SnapshotRecord(
                    backupID: identity.backupID,
                    destinationID: destinationID,
                    manifestPath: "snapshots/p/20261223T000000Z.json",
                    contentDigest: "d"))

            try await database.destinations.remove(id: destinationID)

            let kept = try await database.snapshots.snapshots(backupID: "p")
            #expect(kept.count == 1)
            #expect(try await database.destinations.destination(id: kept[0].destinationID)?.name == "NAS")
        }
    }

    @Test func destinationPathIsUniqueOnlyWhileLive() async throws {
        try await withTempDatabase { database in
            let indexes = try await database.read { db in
                try String.fetchAll(
                    db,
                    sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'destination'")
            }
            #expect(indexes.contains("destination_on_path_while_live"))

            // Two live rows cannot share a path...
            let first = try await database.destinations.add(kind: .external, name: "T7", path: "/Volumes/T7")
            await #expect(throws: (any Error).self) {
                try await database.write { db in
                    var clash = DestinationRecord(kind: .network, name: "Again", path: "/Volumes/T7")
                    try clash.insert(db)
                }
            }
            // ...but a removed one leaves the path free again.
            try await database.destinations.remove(id: try #require(first.id))
            let second = try await database.destinations.add(kind: .cloud, name: "Reused", path: "/Volumes/T7")
            #expect(second.id != first.id)
        }
    }

    @Test func migratingAgainIsANoOpAndKeepsUserData() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            try await database.userData.setNotes("keep me", projectID: projectID)
            try await database.userData.addTag("ukg", projectID: projectID)

            // A second open of the same file runs the migrator again.
            let reopened = try ShelfDatabase(fileURL: database.fileURL)
            #expect(try await reopened.appliedMigrations() == ShelfSchema.migrationNames)

            let data = try await reopened.userData.userData(projectID: projectID)
            #expect(data?.notes == "keep me")
            #expect(data?.tags == ["ukg"])
        }
    }

    /// Pins both the names and their order. A shipped migration is never renamed or reordered:
    /// the database identifies what it has applied by these strings.
    @Test func migrationNamesAreStable() {
        #expect(ShelfSchema.migrationNames == [ShelfSchema.v1, ShelfSchema.v2, ShelfSchema.v3, ShelfSchema.v4, ShelfSchema.v5, ShelfSchema.v6, ShelfSchema.v7])
        #expect(ShelfSchema.v1 == "v1-library")
        #expect(ShelfSchema.v2 == "v2-destinations")
        #expect(ShelfSchema.v3 == "v3-snapshots")
        #expect(ShelfSchema.v4 == "v4-save-log")
        #expect(ShelfSchema.v5 == "v5-archive")
        #expect(ShelfSchema.v6 == "v6-note-pins")
        #expect(ShelfSchema.v7 == "v7-soundcloud")
    }

    @Test func foreignKeysAreEnabled() async throws {
        try await withTempDatabase { database in
            let enabled = try await database.read { db in
                try Int.fetchOne(db, sql: "PRAGMA foreign_keys")
            }
            #expect(enabled == 1)
        }
    }

    @Test func usesWriteAheadLogging() async throws {
        try await withTempDatabase { database in
            let mode = try await database.read { db in
                try String.fetchOne(db, sql: "PRAGMA journal_mode")
            }
            #expect(mode == "wal")
        }
    }

    @Test func databasePathIsInjectable() async throws {
        try await withTempDatabase { database in
            #expect(database.path.hasSuffix("library.db"))
            #expect(database.path.contains("shelf-store-tests-"))
            let defaultURL = try ShelfDatabase.defaultFileURL()
            #expect(defaultURL.path.hasSuffix("Application Support/Shelf/library.db"))
            #expect(database.path != defaultURL.path)
        }
    }
}
