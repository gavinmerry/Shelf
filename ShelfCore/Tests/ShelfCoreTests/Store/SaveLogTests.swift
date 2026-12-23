import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("The save log")
struct SaveLogTests {
    private func input(
        folderPath: String = "/tmp/Night Bus Home",
        displayName: String = "Night Bus Home",
        sets: [SetScanInput]
    ) -> ProjectScanInput {
        ProjectScanInput(folderPath: folderPath, displayName: displayName, sets: sets)
    }

    private func set(
        name: String,
        hash: String?,
        mtime: Double,
        tempo: Double? = 140,
        tracks: Int? = 9,
        version: String? = "12.4.17",
        plugins: [String] = [],
        samples: [String] = []
    ) -> SetScanInput {
        SetScanInput(
            setFile: SetFileRecord(
                path: "/tmp/Night Bus Home/\(name)",
                size: 1234,
                mtime: mtime,
                contentHash: hash,
                liveVersion: version,
                tempo: tempo,
                trackCount: tracks,
                sceneCount: 8),
            samples: samples.map {
                SampleRefRecord(path: $0, resolvedPath: $0, status: .inProject)
            },
            plugins: plugins.map { PluginUseRecord(format: .vst3, name: $0) },
            contentParsed: true)
    }

    @Test func aParsedSaveIsRecorded() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(
                input(sets: [
                    set(name: "Night Bus Home.als", hash: "aaa", mtime: 100,
                        plugins: ["Serum 2", "Pro-Q 4"], samples: ["/a.wav", "/b.wav"]),
                ]))

            let log = try await database.library.saveLog(projectID: projectID)
            #expect(log.count == 1)
            #expect(log[0].setName == "Night Bus Home.als")
            #expect(log[0].contentHash == "aaa")
            #expect(log[0].liveVersion == "12.4.17")
            #expect(log[0].tempo == 140)
            #expect(log[0].trackCount == 9)
            #expect(log[0].uniqueSampleCount == 2)
            #expect(log[0].pluginNames == ["Serum 2", "Pro-Q 4"])
        }
    }

    /// A rescan re-parses every set. Without the unique key that would append a row every time.
    @Test func rescanningTheSameBytesDoesNotAppendASecondRow() async throws {
        try await withTempDatabase { database in
            let scan = input(sets: [set(name: "A.als", hash: "aaa", mtime: 100)])
            let projectID = try await database.library.save(scan)
            _ = try await database.library.save(scan)
            _ = try await database.library.save(scan)

            #expect(try await database.library.saveLogCount(projectID: projectID) == 1)
        }
    }

    @Test func savingAgainWithDifferentBytesAppendsARow() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(
                input(sets: [set(name: "A.als", hash: "aaa", mtime: 100, tracks: 22)]))
            _ = try await database.library.save(
                input(sets: [set(name: "A.als", hash: "bbb", mtime: 200, tracks: 9)]))

            let log = try await database.library.saveLog(projectID: projectID)
            #expect(log.count == 2)
            // Newest first.
            #expect(log.map(\.contentHash) == ["bbb", "aaa"])
            #expect(log.map(\.trackCount) == [9, 22])
        }
    }

    /// CLAUDE.md: set versions are grouped by project folder, not by set name. Live's `Backup/`
    /// files carry an older set name, and they are the same project's history.
    @Test func backupsUnderDifferentNamesJoinTheSameProjectsLog() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(
                input(sets: [
                    set(name: "Night Bus Home.als", hash: "new", mtime: 300),
                    set(name: "Backup/post_ben_ufo [2026-10-26 210033].als", hash: "old", mtime: 100),
                ]))

            let log = try await database.library.saveLog(projectID: projectID)
            #expect(log.count == 2)
            #expect(log.map(\.setName) == [
                "Night Bus Home.als",
                "post_ben_ufo [2026-10-26 210033].als",
            ])
        }
    }

    /// The whole point of the table: it outlives the `Backup/` file Live rotates away.
    @Test func aRowSurvivesTheSetFileDisappearing() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(
                input(sets: [
                    set(name: "A.als", hash: "aaa", mtime: 100),
                    set(name: "Backup/old.als", hash: "old", mtime: 50),
                ]))
            #expect(try await database.library.saveLogCount(projectID: projectID) == 2)

            // The next scan no longer finds the backup; Live deleted it.
            _ = try await database.library.save(
                input(sets: [set(name: "A.als", hash: "aaa", mtime: 100)]))

            #expect(try await database.library.saveLogCount(projectID: projectID) == 2)
        }
    }

    @Test func aSetThatCouldNotBeParsedIsNotLogged() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(
                input(sets: [
                    SetScanInput(
                        setFile: SetFileRecord(path: "/tmp/Night Bus Home/broken.als", mtime: 1),
                        contentParsed: false),
                ]))
            #expect(try await database.library.saveLogCount(projectID: projectID) == 0)
        }
    }

    /// A set parsed before content hashing existed has no hash, and cannot be identified.
    @Test func aSetWithNoContentHashIsNotLogged() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(
                input(sets: [set(name: "A.als", hash: nil, mtime: 100)]))
            #expect(try await database.library.saveLogCount(projectID: projectID) == 0)
        }
    }

    @Test func twoProjectsKeepSeparateLogsEvenForIdenticalBytes() async throws {
        try await withTempDatabase { database in
            let one = try await database.library.save(
                input(folderPath: "/tmp/One", displayName: "One",
                      sets: [set(name: "A.als", hash: "same", mtime: 100)]))
            let two = try await database.library.save(
                input(folderPath: "/tmp/Two", displayName: "Two",
                      sets: [set(name: "A.als", hash: "same", mtime: 100)]))

            #expect(try await database.library.saveLogCount(projectID: one) == 1)
            #expect(try await database.library.saveLogCount(projectID: two) == 1)
        }
    }

    @Test func deletingAProjectTakesItsLogWithIt() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(
                input(sets: [set(name: "A.als", hash: "aaa", mtime: 100)]))
            try await database.library.deleteProject(id: projectID)
            #expect(try await database.library.saveLogCount(projectID: projectID) == 0)
        }
    }

    @Test func aRowWithNoPluginsReadsBackAsAnEmptyList() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(
                input(sets: [set(name: "A.als", hash: "aaa", mtime: 100, plugins: [])]))
            let log = try await database.library.saveLog(projectID: projectID)
            #expect(log[0].pluginNames.isEmpty)
        }
    }
}

@Suite("Set content hashes")
struct SetContentHashTests {
    /// The hash comes from the same read the parser already does, so it costs no extra I/O —
    /// and without it nothing can be written to the save log.
    @Test func indexingTheFixtureFillsTheSetsContentHash() async throws {
        try await withTempDatabase { database in
            let library = try IndexerTestLibrary()
            defer { library.remove() }
            try library.addFixtureProject(named: "Triple Point - UKG Idea 2")
            let indexer = LibraryIndexer(database: database)
            _ = try await indexer.refresh(roots: [library.projectsRoot])

            let projects = try await database.library.projects()
            let project = try #require(projects.first)
            let sets = try await database.library.sets(projectID: try #require(project.id))

            #expect(!sets.isEmpty)
            for set in sets {
                let hash = try #require(set.contentHash, "no content hash for \(set.path)")
                #expect(hash.count == 64)
                #expect(DestinationLayout.isSHA256Hex(hash))
                // It is the hash of the file's actual bytes.
                let onDisk = try FileHash.sha256Hex(contentsOf: URL(fileURLWithPath: set.path))
                #expect(hash == onDisk)
            }
        }
    }
}
