import Foundation
import Testing
@testable import ShelfCore

@Suite("Settings store")
struct SettingsStoreTests {
    struct TitleTemplate: Codable, Sendable, Equatable {
        var template: String
        var includeBPM: Bool
        var tags: [String]
    }

    @Test func unsetKeysReturnTheirDefault() async throws {
        try await withTempDatabase { database in
            let settings = database.settings
            let scanWholeMac = try await settings.value(for: SettingsKeys.scanWholeMac)
            let watchFolders = try await settings.value(for: SettingsKeys.watchLibraryFolders)
            let reference = try await settings.value(for: SettingsKeys.loudnessReferenceLUFS)
            let userLibrary = try await settings.value(for: SettingsKeys.userLibraryPath)
            let raw = try await settings.allRawValues()
            #expect(scanWholeMac == false)
            #expect(watchFolders == true)
            #expect(reference == -14.0)
            #expect(userLibrary == nil)
            #expect(raw.isEmpty)
        }
    }

    @Test func scalarsRoundTrip() async throws {
        try await withTempDatabase { database in
            let settings = database.settings
            try await settings.setValue(true, for: SettingsKeys.scanWholeMac)
            try await settings.setValue(-9.5, for: SettingsKeys.loudnessReferenceLUFS)
            try await settings.setValue(
                "/Users/test/Music/Ableton/User Library",
                for: SettingsKeys.userLibraryPath)
            try await settings.setValue(6, for: SettingsKeys.autoArchiveAfterMonths)

            #expect(try await settings.value(for: SettingsKeys.scanWholeMac) == true)
            #expect(try await settings.value(for: SettingsKeys.loudnessReferenceLUFS) == -9.5)
            #expect(try await settings.value(for: SettingsKeys.userLibraryPath)
                == "/Users/test/Music/Ableton/User Library")
            #expect(try await settings.value(for: SettingsKeys.autoArchiveAfterMonths) == 6)
        }
    }

    @Test func settingTwiceOverwritesRatherThanFailing() async throws {
        try await withTempDatabase { database in
            try await database.settings.setValue(true, for: SettingsKeys.scanWholeMac)
            try await database.settings.setValue(false, for: SettingsKeys.scanWholeMac)
            #expect(try await database.settings.value(for: SettingsKeys.scanWholeMac) == false)
            #expect(try await database.settings.allRawValues().count == 1)
        }
    }

    @Test func removingFallsBackToTheDefault() async throws {
        try await withTempDatabase { database in
            try await database.settings.setValue(true, for: SettingsKeys.scanWholeMac)
            try await database.settings.removeValue(for: SettingsKeys.scanWholeMac)
            #expect(try await database.settings.value(for: SettingsKeys.scanWholeMac) == false)
            #expect(try await database.settings.rawValue(forKey: SettingsKeys.scanWholeMac.name) == nil)
        }
    }

    @Test func optionalsCanBeSetBackToNil() async throws {
        try await withTempDatabase { database in
            try await database.settings.setValue("/Applications/Ableton Live 12 Suite.app", for: SettingsKeys.liveApplicationPath)
            try await database.settings.setValue(nil, for: SettingsKeys.liveApplicationPath)
            #expect(try await database.settings.value(for: SettingsKeys.liveApplicationPath) == nil)
            // The row is still there, holding an explicit null rather than being absent.
            #expect(try await database.settings.rawValue(forKey: SettingsKeys.liveApplicationPath.name) != nil)
        }
    }

    @Test func structuredValuesRoundTrip() async throws {
        try await withTempDatabase { database in
            let key = SettingsKey(
                "soundcloud.title_template",
                default: TitleTemplate(template: "{project} ({bounce})", includeBPM: false, tags: []))
            let value = TitleTemplate(
                template: "{project} — {bounce}",
                includeBPM: true,
                tags: ["ukg", "garage"])
            try await database.settings.setValue(value, for: key)
            #expect(try await database.settings.value(for: key) == value)
        }
    }

    @Test func corruptJSONIsReportedAgainstItsKey() async throws {
        try await withTempDatabase { database in
            try await database.write { db in
                try db.execute(
                    sql: "INSERT INTO settings (key, value_json) VALUES (?, ?)",
                    arguments: [SettingsKeys.loudnessReferenceLUFS.name, "not json"])
            }
            await #expect(throws: ShelfStoreError.settingsValueNotDecodable(
                key: SettingsKeys.loudnessReferenceLUFS.name)) {
                _ = try await database.settings.value(for: SettingsKeys.loudnessReferenceLUFS)
            }
        }
    }

    @Test func settingsSurviveReopeningTheDatabase() async throws {
        try await withTempDatabase { database in
            try await database.settings.setValue(false, for: SettingsKeys.skipLiveBackupFolders)
            let reopened = try ShelfDatabase(fileURL: database.fileURL)
            #expect(try await reopened.settings.value(for: SettingsKeys.skipLiveBackupFolders) == false)
        }
    }
}
