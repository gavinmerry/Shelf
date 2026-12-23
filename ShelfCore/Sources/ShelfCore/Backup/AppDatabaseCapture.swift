import Foundation
import GRDB

public enum AppDatabaseCaptureError: Error, Equatable, Sendable {
    /// `VACUUM INTO` returned without error but nothing landed (principle 4: don't assume a write
    /// that reported success actually happened).
    case copyMissing(path: String)
    /// The copy still needs a journal file beside it to be read, so storing it as one object would
    /// store something that is not a database.
    case sidecarPresent(path: String)
    case integrityCheckFailed(path: String, result: String)
}

/// One finished copy of the app database, waiting in a temp folder for the caller to hash, store
/// and then throw away.
///
/// The caller owns the bytes: the snapshot engine should `defer { copy.discard() }` around putting
/// them in the object store. Nothing here writes into a project folder or a destination, so a
/// failed run leaves a temp folder at worst (principles 1 and 2).
public struct AppDatabaseCopy: Sendable, Equatable {
    public var fileURL: URL
    /// Known already because the copy was just made, so the caller does not re-stat it.
    public var size: Int64

    /// The folder made for this copy alone, which is what `discard()` deletes. Each capture gets
    /// its own folder so discarding one can never take another run's copy with it.
    public var folderURL: URL { fileURL.deletingLastPathComponent() }

    public init(fileURL: URL, size: Int64) {
        self.fileURL = fileURL
        self.size = size
    }

    /// Best-effort: a temp folder that outlives a crashed run is litter, not data loss, so this
    /// does not report a failure the caller could do anything about.
    public func discard() {
        try? FileManager().removeItem(at: folderURL)
    }
}

/// Copies Shelf's own database so a backup run can include it (DESIGN.md §5: "The app's own
/// database (notes, tags, ratings) is included in every backup run so user data survives too").
///
/// Notes, tags, ratings and to-dos exist nowhere else — a rescan rebuilds everything else in
/// `library.db` and none of these — so the copy has to be a *whole* database on its own, not a file
/// that is only readable next to its sidecars.
///
/// **Why `VACUUM INTO`.** `library.db` is a WAL database (`ShelfDatabase` uses a `DatabasePool`),
/// so the most recent commits sit in `library.db-wal` until a checkpoint moves them:
///
/// - Copying `library.db` alone silently drops them. AGENTS.md records this reading as stale and
///   producing a confident but wrong "the cache is empty" conclusion; a backup that loses the last
///   session's notes the same way would be worse, and silent.
/// - Copying all three files makes one backup three objects that mean nothing apart, and a restore
///   that fetches two of them restores a corrupt database.
/// - `sqlite3_backup_*`, which GRDB's `backup(to:)` wraps, copies page 1 verbatim and does nothing
///   about journal mode, so its output is still marked WAL and still wants a `-wal` beside it.
///
/// `VACUUM INTO` writes a fresh rollback-journal database from the writing connection's view of the
/// data, which includes everything in the WAL: one file, no sidecars, nothing left behind. That was
/// checked against a real file rather than taken from the documentation, and `capture()` keeps
/// checking it on every run — see `verify`.
public struct AppDatabaseCapture: Sendable {
    /// Marks the temp folders as Shelf's, so one left behind by a crash is recognisable.
    public static let temporaryFolderPrefix = "shelf-database-capture-"

    /// The names SQLite derives from the database file name. If any of these exists beside a copy,
    /// the copy is not self-contained.
    static let sidecarSuffixes = ["-wal", "-shm", "-journal"]

    let database: ShelfDatabase
    /// Injected so a test never writes next to the real `~/Library/Application Support/Shelf`.
    public let temporaryRoot: URL

    public init(database: ShelfDatabase, temporaryRoot: URL = FileManager().temporaryDirectory) {
        self.database = database
        self.temporaryRoot = temporaryRoot
    }

    /// Makes one copy, into a folder of its own.
    ///
    /// Two copies are two independent files, because a backup run must not depend on the previous
    /// run's copy having been discarded already.
    ///
    /// The vacuum deliberately runs outside a transaction: SQLite refuses to `VACUUM` inside one.
    /// It runs on the writer connection instead, which serialises it against every other write, so
    /// the copy can never catch a multi-statement transaction half applied.
    public func capture() async throws -> AppDatabaseCopy {
        let fileManager = FileManager()
        let folder = temporaryRoot.appendingPathComponent(
            "\(Self.temporaryFolderPrefix)\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        // Named after the source, so a restored copy is recognisably `library.db`. The folder is
        // new, so this path cannot exist — `VACUUM INTO` refuses to overwrite anyway (principle 3).
        let target = folder.appendingPathComponent(
            database.fileURL.lastPathComponent, isDirectory: false)
        do {
            try await database.databaseWriter.vacuum(into: target.path)
            guard fileManager.fileExists(atPath: target.path) else {
                throw AppDatabaseCaptureError.copyMissing(path: target.path)
            }
            try Self.verify(target, fileManager: fileManager)
            let size = (try fileManager.attributesOfItem(atPath: target.path)[.size]
                as? NSNumber)?.int64Value ?? 0
            return AppDatabaseCopy(fileURL: target, size: size)
        } catch {
            // Nothing half-made is left for a later run, or for the caller, to mistake for a copy.
            try? fileManager.removeItem(at: folder)
            throw error
        }
    }

    /// Principle 4, applied to the one thing that can go wrong invisibly here: a copy that is still
    /// a WAL database looks fine until it is restored on a machine where the `-wal` is long gone.
    ///
    /// The read-only connection is the check as much as the vehicle for it: SQLite cannot open a
    /// WAL-marked database read-only when there is no `-wal` file to read, so a copy that came out
    /// WAL-marked fails here rather than being stored. Read-only also means this cannot be the
    /// thing that creates the sidecars it just denied.
    static func verify(_ url: URL, fileManager: FileManager) throws {
        for suffix in sidecarSuffixes {
            let sidecar = URL(fileURLWithPath: url.path + suffix)
            if fileManager.fileExists(atPath: sidecar.path) {
                throw AppDatabaseCaptureError.sidecarPresent(path: sidecar.path)
            }
        }

        var configuration = Configuration()
        configuration.readonly = true
        let connection = try DatabaseQueue(path: url.path, configuration: configuration)
        defer { try? connection.close() }
        let result = try connection.read { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check") ?? ""
        }
        guard result == "ok" else {
            throw AppDatabaseCaptureError.integrityCheckFailed(path: url.path, result: result)
        }
    }
}
