import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Record round-trips")
struct RecordRoundTripTests {
    // An exact millisecond so GRDB's date storage round-trips bit for bit.
    static let date = Date(timeIntervalSince1970: 1_766_000_000)

    @Test func libraryFolderRoundTrips() async throws {
        try await withTempDatabase { database in
            let written = try await database.write { db -> LibraryFolderRecord in
                var folder = LibraryFolderRecord(
                    path: "/Users/test/Music/Ableton",
                    bookmark: Data([1, 2, 3]),
                    addedAt: Self.date)
                try folder.insert(db)
                return folder
            }
            let read = try await database.read { db in
                try LibraryFolderRecord.fetchOne(db, key: written.id!)
            }
            #expect(read == written)
            #expect(read?.bookmark == Data([1, 2, 3]))
        }
    }

    @Test func projectRoundTrips() async throws {
        try await withTempDatabase { database in
            let written = try await database.write { db -> ProjectRecord in
                var project = ProjectRecord(
                    folderPath: "/tmp/Projects/Night Bus Home",
                    displayName: "Night Bus Home",
                    status: .mixing,
                    rating: 4,
                    notes: "needs a new intro",
                    createdAt: Self.date,
                    lastModified: Self.date,
                    archived: false)
                try project.insert(db)
                return project
            }
            let read = try await database.read { db in
                try ProjectRecord.fetchOne(db, key: written.id!)
            }
            #expect(read == written)
            #expect(read?.status == .mixing)
        }
    }

    @Test func setFileRoundTripsWithFixtureValues() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let written = try await database.write { db -> SetFileRecord in
                var set = SetFileRecord(
                    projectID: projectID,
                    path: Fixture.currentSetPath,
                    isBackup: false,
                    size: 123_456,
                    mtime: 1_766_000_000.25,
                    contentHash: "abc123",
                    liveVersion: "Ableton Live 12.4.17",
                    tempo: 139.5,
                    timeSig: "4/4",
                    keyRoot: 0,
                    keyScale: 0,
                    inKey: true,
                    trackCount: 9,
                    sceneCount: 8,
                    arrangementEndBeats: 112,
                    parsedJSON: #"{"ok":true}"#)
                try set.insert(db)
                return set
            }
            let read = try await database.read { db in
                try SetFileRecord.fetchOne(db, key: written.id!)
            }
            #expect(read == written)
            #expect(read?.tempo == 139.5)
            #expect(read?.mtime == 1_766_000_000.25)
        }
    }

    @Test func sampleRefRoundTrips() async throws {
        try await withTempDatabase { database in
            let setID = try await insertSet(database)
            let written = try await database.write { db -> SampleRefRecord in
                var sample = SampleRefRecord(
                    setID: setID,
                    path: "/Users/someone/Samples/Splice/kick.wav",
                    relativePath: "Samples/Splice/kick.wav",
                    relativePathType: 6,
                    resolvedPath: nil,
                    status: .missing,
                    originalSize: 409_600,
                    originalCrc: 65_123)
                try sample.insert(db)
                return sample
            }
            let read = try await database.read { db in
                try SampleRefRecord.fetchOne(db, key: written.id!)
            }
            #expect(read == written)
            #expect(read?.status == .missing)
            #expect(read?.resolvedPath == nil)
        }
    }

    @Test func pluginUseRoundTripsIncludingTrackNames() async throws {
        try await withTempDatabase { database in
            let setID = try await insertSet(database)
            let written = try await database.write { db -> PluginUseRecord in
                var plugin = PluginUseRecord(
                    setID: setID,
                    format: .audioUnit,
                    name: "Pro-Q 3",
                    maker: "FabFilter",
                    uidOrCodes: "aufx Fq3m Fabf",
                    count: 2,
                    trackNames: ["DRUMS", "A-Reverb | EchoBoy"])
                try plugin.insert(db)
                return plugin
            }
            let read = try await database.read { db in
                try PluginUseRecord.fetchOne(db, key: written.id!)
            }
            #expect(read == written)
            #expect(read?.trackNames == ["DRUMS", "A-Reverb | EchoBoy"])

            let json = try await database.read { db in
                try String.fetchOne(db, sql: "SELECT track_names_json FROM plugin_use")
            }
            #expect(json == #"["DRUMS","A-Reverb | EchoBoy"]"#)
        }
    }

    @Test func installedPluginRoundTrips() async throws {
        try await withTempDatabase { database in
            let written = try await database.write { db -> InstalledPluginRecord in
                var plugin = InstalledPluginRecord(
                    format: .vst3,
                    name: "Phase Plant",
                    maker: "Kilohearts",
                    version: "2.2.9",
                    bundlePath: "/Library/Audio/Plug-Ins/VST3/Phase Plant.vst3",
                    codes: nil)
                try plugin.insert(db)
                return plugin
            }
            let read = try await database.read { db in
                try InstalledPluginRecord.fetchOne(db, key: written.id!)
            }
            #expect(read == written)
        }
    }

    @Test func bounceRoundTrips() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let written = try await database.write { db -> BounceRecord in
                var bounce = BounceRecord(
                    projectID: projectID,
                    path: "/tmp/Projects/Night Bus Home/mix v3.wav",
                    size: 50_000_000,
                    mtime: 1_766_000_000.5,
                    hash: "deadbeef",
                    duration: 212.4,
                    sampleRate: 48_000,
                    lufsI: -9.3,
                    lufsStMax: -7.1,
                    truePeak: 0.8,
                    lra: 5.2,
                    correlation: 0.72,
                    peaksPath: "/tmp/peaks/deadbeef.peaks",
                    listeningCopyPath: nil)
                try bounce.insert(db)
                return bounce
            }
            let read = try await database.read { db in
                try BounceRecord.fetchOne(db, key: written.id!)
            }
            #expect(read == written)
            #expect(read?.lufsI == -9.3)
        }
    }

    @Test func todoRoundTrips() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let todo = try await database.userData.addTodo("fix the hats", projectID: projectID)
            #expect(todo.id != nil)
            #expect(todo.position == 0)
            let read = try await database.userData.todos(projectID: projectID)
            #expect(read == [todo])
        }
    }

    @Test func settingsRowRoundTrips() async throws {
        try await withTempDatabase { database in
            try await database.settings.setValue(-11.5, for: SettingsKeys.loudnessReferenceLUFS)
            let raw = try await database.settings.rawValue(forKey: SettingsKeys.loudnessReferenceLUFS.name)
            #expect(raw != nil)
            #expect(try await database.settings.value(for: SettingsKeys.loudnessReferenceLUFS) == -11.5)
        }
    }

    @Test func columnNamesAreSnakeCase() async throws {
        try await withTempDatabase { database in
            let columns = try await database.read { db in
                try db.columns(in: "set_file").map(\.name)
            }
            #expect(columns.contains("project_id"))
            #expect(columns.contains("arrangement_end_beats"))
            #expect(columns.contains("parsed_json"))
            #expect(columns.contains("in_key"))
            #expect(!columns.contains("projectId"))
        }
    }

    private func insertSet(_ database: ShelfDatabase) async throws -> Int64 {
        let projectID = try await makeProject(database)
        return try await database.write { db in
            var set = SetFileRecord(projectID: projectID, path: "/tmp/Projects/Night Bus Home/set.als")
            try set.insert(db)
            return set.id!
        }
    }
}
