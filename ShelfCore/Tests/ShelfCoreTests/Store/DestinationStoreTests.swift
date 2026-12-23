import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Backup destinations")
struct DestinationStoreTests {
    @Test func addingAndReadingBack() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            #expect(try await store.destinations().isEmpty)

            let ssd = try await store.add(
                kind: .external,
                name: "Studio T7",
                path: "/Volumes/T7/Backups",
                addedAt: Date(timeIntervalSince1970: 100))
            let nas = try await store.add(
                kind: .network,
                name: "NAS",
                path: "/Volumes/music-backup",
                useForArchives: false,
                addedAt: Date(timeIntervalSince1970: 200))

            let all = try await store.destinations()
            #expect(all.map(\.name) == ["Studio T7", "NAS"])
            #expect(all.map(\.kind) == [.external, .network])
            #expect(ssd.id != nas.id)
            #expect(try await store.destination(id: #require(ssd.id))?.name == "Studio T7")
            #expect(try await store.destination(path: "/Volumes/music-backup")?.name == "NAS")
        }
    }

    @Test func rolesDecideWhichDestinationsAReceivesWhat() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            try await store.add(kind: .external, name: "Both", path: "/Volumes/Both")
            try await store.add(
                kind: .cloud, name: "Archives only", path: "/Cloud/Archive",
                useForBackups: false, useForArchives: true)
            try await store.add(
                kind: .network, name: "Backups only", path: "/Volumes/NAS",
                useForBackups: true, useForArchives: false)

            #expect(try await store.destinationsForBackups().map(\.name) == ["Both", "Backups only"])
            #expect(try await store.destinationsForArchives().map(\.name) == ["Both", "Archives only"])
        }
    }

    @Test func addingTheSameFolderTwiceIsRefused() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            try await store.add(kind: .external, name: "T7", path: "/Volumes/T7")

            await #expect(throws: ShelfStoreError.destinationPathInUse(path: "/Volumes/T7")) {
                try await store.add(kind: .network, name: "Same folder", path: "/Volumes/T7")
            }
            // A trailing slash is the same folder.
            await #expect(throws: ShelfStoreError.destinationPathInUse(path: "/Volumes/T7")) {
                try await store.add(kind: .network, name: "Same folder", path: "/Volumes/T7/")
            }
            #expect(try await store.destinations().count == 1)
        }
    }

    /// Removal has to be survivable: DESIGN.md §3.7 keeps showing where an archived project's
    /// copies went, and those rows point at this one.
    @Test func removingHidesTheRowWithoutDeletingIt() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            let nas = try await store.add(kind: .network, name: "NAS", path: "/Volumes/NAS")
            let id = try #require(nas.id)

            try await store.remove(id: id, at: Date(timeIntervalSince1970: 500))

            #expect(try await store.destinations().isEmpty)
            #expect(try await store.destinationsForBackups().isEmpty)
            let kept = try #require(try await store.destination(id: id))
            #expect(kept.isRemoved)
            #expect(kept.removedAt == Date(timeIntervalSince1970: 500))
            #expect(kept.path == "/Volumes/NAS")
            #expect(try await store.destinations(includingRemoved: true).count == 1)
        }
    }

    @Test func removingTheSameDestinationTwiceIsAnError() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            let id = try #require(try await store.add(kind: .cloud, name: "C", path: "/Cloud/A").id)
            try await store.remove(id: id)
            await #expect(throws: ShelfStoreError.unknownDestination(id: id)) {
                try await store.remove(id: id)
            }
        }
    }

    @Test func aRemovedFolderCanBeReinstatedToItsOldID() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            let first = try await store.add(kind: .external, name: "T7", path: "/Volumes/T7")
            let id = try #require(first.id)
            try await store.remove(id: id)

            try await store.reinstate(id: id)
            #expect(try await store.destinations().map(\.id) == [id])

            // While it is live again, the path is taken.
            await #expect(throws: ShelfStoreError.destinationPathInUse(path: "/Volumes/T7")) {
                try await store.add(kind: .external, name: "Clash", path: "/Volumes/T7")
            }
        }
    }

    @Test func reinstatingIsRefusedWhenAnotherDestinationTookThePath() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            let id = try #require(try await store.add(kind: .external, name: "T7", path: "/Volumes/T7").id)
            try await store.remove(id: id)
            try await store.add(kind: .network, name: "New owner", path: "/Volumes/T7")

            await #expect(throws: ShelfStoreError.destinationPathInUse(path: "/Volumes/T7")) {
                try await store.reinstate(id: id)
            }
        }
    }

    @Test func renamingAndRetargetingAnUnknownDestinationThrows() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            await #expect(throws: ShelfStoreError.unknownDestination(id: 404)) {
                try await store.rename("Nope", id: 404)
            }
            await #expect(throws: ShelfStoreError.unknownDestination(id: 404)) {
                try await store.setRoles(useForBackups: false, useForArchives: false, id: 404)
            }
            await #expect(throws: ShelfStoreError.unknownDestination(id: 404)) {
                try await store.updatePath("/Volumes/Elsewhere", id: 404)
            }
        }
    }

    @Test func renamingAndRolesAndMovesStick() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            let id = try #require(try await store.add(kind: .external, name: "Untitled", path: "/Volumes/T7").id)

            try await store.rename("Studio T7", id: id)
            try await store.setRoles(useForBackups: false, useForArchives: true, id: id)
            try await store.updatePath("/Volumes/T7 (1)", id: id)

            let record = try #require(try await store.destination(id: id))
            #expect(record.name == "Studio T7")
            #expect(record.useForBackups == false)
            #expect(record.useForArchives == true)
            #expect(record.path == "/Volumes/T7 (1)")
            #expect(try await store.destinationsForBackups().isEmpty)
        }
    }

    @Test func movingOntoAnotherLiveDestinationIsRefused() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            let id = try #require(try await store.add(kind: .external, name: "A", path: "/Volumes/A").id)
            try await store.add(kind: .external, name: "B", path: "/Volumes/B")

            await #expect(throws: ShelfStoreError.destinationPathInUse(path: "/Volumes/B")) {
                try await store.updatePath("/Volumes/B", id: id)
            }
            #expect(try await store.destination(id: id)?.path == "/Volumes/A")
        }
    }

    /// Paths are normalised on the way in so the policy, the engine and the scan all compare the
    /// same string (`PathKey`).
    @Test func pathsAreNormalisedOnTheWayIn() async throws {
        try await withTempDatabase { database in
            let store = database.destinations
            let added = try await store.add(kind: .cloud, name: "Cloud", path: "/Cloud/Music Archive/")
            #expect(added.path == "/Cloud/Music Archive")
            #expect(try await store.destination(path: "/Cloud/Music Archive/")?.id == added.id)
        }
    }

    @Test func policyContextIsReadFromTheDatabase() async throws {
        try await withTempDatabase { database in
            try await database.library.addLibraryFolder(path: "/Users/x/Music/Ableton")
            _ = try await makeProject(database, folderPath: "/Users/x/Music/Ableton/Night Bus Home")
            let removed = try await database.destinations.add(
                kind: .external, name: "Gone", path: "/Volumes/Gone")
            try await database.destinations.add(kind: .network, name: "NAS", path: "/Volumes/NAS")
            try await database.destinations.remove(id: try #require(removed.id))

            let context = try await database.destinations.policyContext(
                applicationSupportPath: "/Users/x/Library/Application Support/Shelf")

            #expect(context.libraryFolderPaths == ["/Users/x/Music/Ableton"])
            #expect(context.projectFolderPaths == ["/Users/x/Music/Ableton/Night Bus Home"])
            // A removed destination no longer blocks its folder.
            #expect(context.destinationPaths == ["/Volumes/NAS"])
            #expect(context.applicationSupportPath == "/Users/x/Library/Application Support/Shelf")
        }
    }

    /// The author's own `library.db` is already at v1 and holds notes nothing can regenerate.
    @Test func aV1DatabaseUpgradesInPlaceAndKeepsItsUserData() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-v1-upgrade-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("library.db")

        // Build a database with v1 only, as a build before this change would have left it.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let pool = try DatabasePool(path: fileURL.path, configuration: ShelfDatabase.makeConfiguration())
        try ShelfSchema.migrator().migrate(pool, upTo: ShelfSchema.v1)
        let projectID = try await pool.write { db -> Int64 in
            try db.execute(
                sql: """
                    INSERT INTO project (folder_path, display_name, status, notes, archived)
                    VALUES ('/tmp/Night Bus Home', 'Night Bus Home', 'mixing', 'keep me', 0)
                    """)
            return db.lastInsertedRowID
        }
        try await pool.close()

        // Reopening runs the migrator, which now knows about v2.
        let database = try ShelfDatabase(fileURL: fileURL)
        #expect(try await database.appliedMigrations() == ShelfSchema.migrationNames)
        let data = try #require(try await database.userData.userData(projectID: projectID))
        #expect(data.notes == "keep me")
        #expect(data.status == .mixing)
        // And the new table is usable straight away.
        try await database.destinations.add(kind: .external, name: "T7", path: "/Volumes/T7")
        #expect(try await database.destinations.destinations().count == 1)
    }
}
