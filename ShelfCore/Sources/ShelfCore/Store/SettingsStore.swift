import Foundation
import GRDB

/// A typed key for the `settings(key, value_json)` table.
public struct SettingsKey<Value: Codable & Sendable>: Sendable {
    public let name: String
    public let defaultValue: Value

    public init(_ name: String, default defaultValue: Value) {
        self.name = name
        self.defaultValue = defaultValue
    }
}

/// The settings Shelf needs in Phase 1 (DESIGN.md §3.5). Adding a key needs no migration.
public enum SettingsKeys {
    public static let scanWholeMac = SettingsKey("library.scan_whole_mac", default: false)
    public static let watchLibraryFolders = SettingsKey("library.watch_folders", default: true)
    public static let skipLiveBackupFolders = SettingsKey("library.skip_live_backup_folders", default: true)
    /// Live's User Library root, used to resolve `RelativePathType` 6 samples (DESIGN.md §4.8).
    public static let userLibraryPath = SettingsKey<String?>("library.user_library_path", default: nil)
    public static let treatProjectAudioAsBounces = SettingsKey("bounces.treat_project_audio_as_bounces", default: true)
    public static let outputDeviceUID = SettingsKey<String?>("audio.output_device_uid", default: nil)
    public static let loudnessReferenceLUFS = SettingsKey("audio.loudness_reference_lufs", default: -14.0)
    public static let matchLoudnessWhenComparing = SettingsKey("audio.match_loudness", default: true)
    public static let autoArchiveAfterMonths = SettingsKey<Int?>("statuses.auto_archive_after_months", default: nil)
    public static let liveApplicationPath = SettingsKey<String?>("live.application_path", default: nil)
    public static let countTimeInLive = SettingsKey("live.count_time_in_live", default: false)
}

/// Typed key/value storage backed by `settings(key, value_json)`.
public struct SettingsStore: Sendable {
    let database: ShelfDatabase
    var pool: DatabasePool { database.pool }

    public init(database: ShelfDatabase) {
        self.database = database
    }

    public func value<Value>(for key: SettingsKey<Value>) async throws -> Value {
        guard let json = try await rawValue(forKey: key.name) else { return key.defaultValue }
        do {
            return try Self.decode(Value.self, from: json)
        } catch {
            throw ShelfStoreError.settingsValueNotDecodable(key: key.name)
        }
    }

    public func setValue<Value>(_ value: Value, for key: SettingsKey<Value>) async throws {
        let json = try Self.encode(value)
        try await pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO settings (key, value_json) VALUES (?, ?)
                    ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json
                    """,
                arguments: [key.name, json])
        }
    }

    /// Forgets the stored value, so reads fall back to the key's default.
    public func removeValue<Value>(for key: SettingsKey<Value>) async throws {
        try await removeValue(forKey: key.name)
    }

    public func removeValue(forKey name: String) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM settings WHERE key = ?", arguments: [name])
        }
    }

    public func rawValue(forKey name: String) async throws -> String? {
        try await pool.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT value_json FROM settings WHERE key = ?",
                arguments: [name])
        }
    }

    /// Every stored setting, as raw JSON. Useful for diagnostics and support.
    public func allRawValues() async throws -> [String: String] {
        try await pool.read { db in
            var values: [String: String] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT key, value_json FROM settings") {
                let key: String = row["key"]
                let json: String = row["value_json"]
                values[key] = json
            }
            return values
        }
    }

    // MARK: - JSON

    // Values are boxed in a one-element array so scalars (Bool, Int, String, nil) encode without
    // relying on top-level JSON fragment support.
    private struct Box<Value: Codable>: Codable {
        var value: Value
    }

    static func encode<Value: Codable>(_ value: Value) throws -> String {
        let data = try JSONEncoder().encode(Box(value: value))
        return String(decoding: data, as: UTF8.self)
    }

    static func decode<Value: Codable>(_ type: Value.Type, from json: String) throws -> Value {
        try JSONDecoder().decode(Box<Value>.self, from: Data(json.utf8)).value
    }
}
