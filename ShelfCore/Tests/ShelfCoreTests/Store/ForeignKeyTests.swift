import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Foreign keys")
struct ForeignKeyTests {
    @Test func deletingAProjectCascadesEverythingBelowIt() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())
            try await database.userData.addTag("ukg", projectID: projectID)
            try await database.userData.addTodo("fix the hats", projectID: projectID)

            let before = try await counts(database)
            #expect(before["set_file"]! > 0)
            #expect(before["sample_ref"]! > 0)
            #expect(before["plugin_use"]! > 0)
            #expect(before["bounce"]! > 0)

            try await database.library.deleteProject(id: projectID)

            let after = try await counts(database)
            for (table, count) in after {
                #expect(count == 0, "\(table) still has \(count) rows")
            }
        }
    }

    @Test func deletingASetCascadesSamplesAndPlugins() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())
            let sets = try await database.library.sets(projectID: projectID)
            let victim = try #require(sets.first { $0.isBackup })

            try await database.write { db in
                try db.execute(sql: "DELETE FROM set_file WHERE id = ?", arguments: [victim.id!])
            }

            let orphanSamples = try await database.read { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM sample_ref WHERE set_id = ?",
                    arguments: [victim.id!])
            }
            let orphanPlugins = try await database.read { db in
                try Int.fetchOne(
                    db,
                    sql: "SELECT COUNT(*) FROM plugin_use WHERE set_id = ?",
                    arguments: [victim.id!])
            }
            #expect(orphanSamples == 0)
            #expect(orphanPlugins == 0)
        }
    }

    @Test func deletingTheCurrentSetClearsThePointerRatherThanDanglingIt() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(fixtureScan())
            let current = try #require(try await database.library.currentSet(projectID: projectID))

            try await database.write { db in
                try db.execute(sql: "DELETE FROM set_file WHERE id = ?", arguments: [current.id!])
            }

            let project = try await database.library.project(id: projectID)
            #expect(project?.currentSetID == nil)
            #expect(try await database.library.currentSet(projectID: projectID) == nil)
        }
    }

    @Test func childRowsCannotPointAtAMissingParent() async throws {
        try await withTempDatabase { database in
            await #expect(throws: DatabaseError.self) {
                try await database.write { db in
                    try db.execute(
                        sql: "INSERT INTO tag (project_id, tag) VALUES (?, ?)",
                        arguments: [9999, "ghost"])
                }
            }
            await #expect(throws: DatabaseError.self) {
                try await database.write { db in
                    try db.execute(
                        sql: "INSERT INTO sample_ref (set_id, status) VALUES (?, ?)",
                        arguments: [9999, "missing"])
                }
            }
        }
    }

    @Test func ratingIsConstrainedToZeroThroughFive() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            await #expect(throws: DatabaseError.self) {
                try await database.write { db in
                    try db.execute(
                        sql: "UPDATE project SET rating = 9 WHERE id = ?",
                        arguments: [projectID])
                }
            }
            // The typed API clamps instead of throwing.
            try await database.userData.setRating(9, projectID: projectID)
            #expect(try await database.library.project(id: projectID)?.rating == 5)
            try await database.userData.setRating(-3, projectID: projectID)
            #expect(try await database.library.project(id: projectID)?.rating == 0)
            try await database.userData.setRating(nil, projectID: projectID)
            #expect(try await database.library.project(id: projectID)?.rating == nil)
        }
    }

    private func counts(_ database: ShelfDatabase) async throws -> [String: Int] {
        try await database.read { db in
            var result: [String: Int] = [:]
            for table in ["project", "tag", "todo", "set_file", "sample_ref", "plugin_use", "bounce"] {
                result[table] = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
            }
            return result
        }
    }
}

/// A scan input shaped like the real fixture (fixtures/README.md): the current set plus its four
/// Live auto-backups, 10 unique samples of which 5 are missing, and the four plugins. Paths, sizes
/// and mtimes come from the real files on disk. The one bounce row is invented — the fixture has
/// none — so that the bounce table is exercised.
func fixtureScan() throws -> ProjectScanInput {
    let currentPath = Fixture.currentSetPath
    let currentAttributes = try Fixture.attributes(ofFileAt: currentPath)

    let inProjectSamples = (1...5).map { index in
        SampleRefRecord(
            path: "/Users/gavinmerry/Music/Ableton/Triple Point - UKG Idea 2/Samples/Processed/Crop/crop \(index).aif",
            relativePath: "Samples/Processed/Crop/crop \(index).aif",
            relativePathType: 3,
            resolvedPath: "\(Fixture.projectFolder.path)/Samples/Processed/Crop/crop \(index).aif",
            status: .inProject,
            originalSize: 1_000 * Int64(index))
    }
    let missingSamples = (1...5).map { index in
        SampleRefRecord(
            path: "/Users/gavinmerry/Music/Ableton/User Library/Samples/Splice/splice \(index).wav",
            relativePath: "Samples/Splice/splice \(index).wav",
            relativePathType: 6,
            resolvedPath: nil,
            status: .missing)
    }
    let plugins = [
        PluginUseRecord(format: .vst3, name: "Phase Plant", maker: "Kilohearts", uidOrCodes: "uid-pp", trackNames: ["7-Phase Plant"]),
        PluginUseRecord(format: .vst3, name: "EchoBoy", maker: "SoundToys", uidOrCodes: "uid-eb", trackNames: ["A-Reverb | EchoBoy"]),
        PluginUseRecord(format: .vst3, name: "FASTERMASTER", uidOrCodes: "uid-fm", trackNames: ["Main"]),
        PluginUseRecord(format: .audioUnit, name: "Pro-Q 3", maker: "FabFilter", uidOrCodes: "aufx Fq3m Fabf", trackNames: ["DRUMS"]),
    ]

    var sets: [SetScanInput] = [
        SetScanInput(
            setFile: SetFileRecord(
                path: currentPath,
                isBackup: false,
                size: currentAttributes.size,
                mtime: currentAttributes.mtime,
                contentHash: "current-hash",
                liveVersion: "Ableton Live 12.4.17",
                tempo: 139.5,
                timeSig: "4/4",
                keyRoot: 0,
                keyScale: 0,
                inKey: true,
                trackCount: 9,
                sceneCount: 8,
                arrangementEndBeats: 112),
            samples: inProjectSamples + missingSamples,
            plugins: plugins),
    ]

    for path in try Fixture.backupSetPaths() {
        let attributes = try Fixture.attributes(ofFileAt: path)
        sets.append(SetScanInput(
            setFile: SetFileRecord(
                path: path,
                isBackup: true,
                size: attributes.size,
                mtime: attributes.mtime,
                contentHash: "hash-\((path as NSString).lastPathComponent)",
                liveVersion: "Ableton Live 12.4.17",
                tempo: 139.5,
                trackCount: 9,
                sceneCount: 8),
            samples: [inProjectSamples[0]],
            plugins: [plugins[0]]))
    }

    return ProjectScanInput(
        folderPath: Fixture.projectFolder.path,
        displayName: "Triple Point - UKG Idea 2",
        createdAt: Date(timeIntervalSince1970: 1_761_000_000),
        lastModified: Date(timeIntervalSince1970: 1_766_000_000),
        sets: sets,
        currentSetPath: currentPath,
        bounces: [
            BounceRecord(
                path: "\(Fixture.projectFolder.path)/mix v1.wav",
                size: 1_024,
                mtime: 1_766_000_001,
                hash: "bounce-hash"),
        ])
}
