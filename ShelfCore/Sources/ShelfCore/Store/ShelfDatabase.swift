import Foundation
import GRDB

/// The app's SQLite database (DESIGN.md §2, §9).
///
/// Lives at `~/Library/Application Support/Shelf/library.db` in the app, but the location is
/// always injected so tests never touch the real one.
///
/// A `DatabasePool` is used rather than a queue so that a long library scan writing thousands of
/// rows never blocks the UI's reads: SQLite's WAL mode lets readers see the last committed
/// snapshot while a write transaction is open.
public final class ShelfDatabase: Sendable {
    public let fileURL: URL
    let pool: DatabasePool

    /// Shown in Settings → Data & privacy (DESIGN.md §3.5).
    public var path: String { fileURL.path }

    /// Escape hatch for `ValueObservation` and anything the typed stores do not cover yet.
    public var databaseWriter: any DatabaseWriter { pool }

    public var library: LibraryStore { LibraryStore(database: self) }
    public var userData: UserDataStore { UserDataStore(database: self) }
    public var settings: SettingsStore { SettingsStore(database: self) }
    public var destinations: DestinationStore { DestinationStore(database: self) }
    public var snapshots: SnapshotStore { SnapshotStore(database: self) }
    public var archives: ArchiveStore { ArchiveStore(database: self) }
    public var notePins: NotePinStore { NotePinStore(database: self) }
    public var soundCloud: SoundCloudUploadStore { SoundCloudUploadStore(database: self) }

    /// Opens (creating if needed) the database at `fileURL` and migrates it to the current schema.
    public init(
        fileURL: URL,
        configuration: Configuration = ShelfDatabase.makeConfiguration(),
        fileManager: FileManager = .default
    ) throws {
        self.fileURL = fileURL
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        self.pool = try DatabasePool(path: fileURL.path, configuration: configuration)
        try ShelfSchema.migrator().migrate(pool)
    }

    /// `~/Library/Application Support/Shelf/library.db`.
    public static func defaultFileURL(fileManager: FileManager = .default) throws -> URL {
        let support = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false)
        return support
            .appendingPathComponent(AppInfo.storageDirectoryName, isDirectory: true)
            .appendingPathComponent("library.db", isDirectory: false)
    }

    public static func openDefault(fileManager: FileManager = .default) throws -> ShelfDatabase {
        try ShelfDatabase(fileURL: defaultFileURL(fileManager: fileManager), fileManager: fileManager)
    }

    public static func makeConfiguration() -> Configuration {
        var configuration = Configuration()
        configuration.foreignKeysEnabled = true
        // A rescan and a user edit can collide; wait rather than failing with SQLITE_BUSY.
        configuration.busyMode = .timeout(5)
        return configuration
    }

    /// The migrations applied to this file, oldest first.
    public func appliedMigrations() async throws -> [String] {
        let migrator = ShelfSchema.migrator()
        return try await pool.read { db in
            try migrator.appliedMigrations(db)
        }
    }

    /// Flushes the WAL into the main database file. Worth calling before the file is backed up.
    public func checkpoint() async throws {
        try await pool.writeWithoutTransaction { db in
            _ = try db.checkpoint(.truncate)
        }
    }

    /// Runs a read on the database pool. Safe to call from the main actor; it does not block it.
    public func read<T: Sendable>(_ body: @Sendable @escaping (Database) throws -> T) async throws -> T {
        try await pool.read(body)
    }

    /// Runs a write in a transaction.
    public func write<T: Sendable>(_ body: @Sendable @escaping (Database) throws -> T) async throws -> T {
        try await pool.write(body)
    }
}
