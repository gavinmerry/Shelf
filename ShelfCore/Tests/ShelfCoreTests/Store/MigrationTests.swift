import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Schema migrations")
struct MigrationTests {
    @Test func appliesFromEmpty() async throws {
        try await withTempDatabase { database in
            #expect(try await database.appliedMigrations() == [ShelfSchema.v1])
            let tables = try await database.read { db in
                try String.fetchAll(
                    db,
                    sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
            }
            for expected in [
                "library_folder", "project", "tag", "todo", "set_file", "sample_ref",
                "plugin_use", "installed_plugin", "bounce", "settings",
            ] {
                #expect(tables.contains(expected), "missing table \(expected)")
            }
        }
    }

    @Test func phaseTwoAndThreeTablesAreNotThereYet() async throws {
        try await withTempDatabase { database in
            let tables = try await database.read { db in
                try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
            }
            for later in ["snapshot", "destination", "archive", "soundcloud_upload", "note_pin", "save_log"] {
                #expect(!tables.contains(later))
            }
        }
    }

    @Test func migratingAgainIsANoOpAndKeepsUserData() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            try await database.userData.setNotes("keep me", projectID: projectID)
            try await database.userData.addTag("ukg", projectID: projectID)

            // A second open of the same file runs the migrator again.
            let reopened = try ShelfDatabase(fileURL: database.fileURL)
            #expect(try await reopened.appliedMigrations() == [ShelfSchema.v1])

            let data = try await reopened.userData.userData(projectID: projectID)
            #expect(data?.notes == "keep me")
            #expect(data?.tags == ["ukg"])
        }
    }

    @Test func migrationNamesAreStable() {
        #expect(ShelfSchema.migrationNames == [ShelfSchema.v1])
        #expect(ShelfSchema.v1 == "v1-library")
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
