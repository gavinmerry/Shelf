import Foundation
import GRDB

/// Backup identities, snapshot rows and the file hash cache (DESIGN.md §5, §9).
public struct SnapshotStore: Sendable {
    let database: ShelfDatabase
    var pool: DatabasePool { database.pool }

    public init(database: ShelfDatabase) {
        self.database = database
    }

    // MARK: - Backup identity

    /// Finds the identity for a project folder, minting one the first time.
    ///
    /// `makeID` is injected so tests get stable ids; in the app it is a UUID string.
    public func adoptIdentity(
        folderPath: String,
        displayName: String,
        now: Date = Date(),
        makeID: @Sendable () -> String = { UUID().uuidString }
    ) async throws -> ProjectBackupIdentity {
        let key = PathKey.normalise(folderPath)
        let id = makeID()
        return try await pool.write { db in
            if let existing = try ProjectBackupIdentity.fetchOne(
                db,
                sql: "SELECT * FROM project_backup_identity WHERE folder_path = ?",
                arguments: [key]
            ) {
                // The folder is the same; the name may have been edited since.
                if existing.displayName != displayName {
                    try db.execute(
                        sql: "UPDATE project_backup_identity SET display_name = ? WHERE backup_id = ?",
                        arguments: [displayName, existing.backupID])
                    var updated = existing
                    updated.displayName = displayName
                    return updated
                }
                return existing
            }
            var identity = ProjectBackupIdentity(
                backupID: id,
                folderPath: key,
                displayName: displayName,
                createdAt: now)
            try identity.insert(db)
            try db.execute(
                sql: "UPDATE project SET backup_id = ? WHERE folder_path = ?",
                arguments: [identity.backupID, key])
            return identity
        }
    }

    public func identity(folderPath: String) async throws -> ProjectBackupIdentity? {
        let key = PathKey.normalise(folderPath)
        return try await pool.read { db in
            try ProjectBackupIdentity.fetchOne(
                db,
                sql: "SELECT * FROM project_backup_identity WHERE folder_path = ?",
                arguments: [key])
        }
    }

    public func identity(backupID: String) async throws -> ProjectBackupIdentity? {
        try await pool.read { db in
            try ProjectBackupIdentity.fetchOne(db, key: backupID)
        }
    }

    /// Follows a project folder that moved, keeping its snapshot history attached.
    public func moveIdentity(backupID: String, toFolderPath path: String) async throws {
        let key = PathKey.normalise(path)
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE project_backup_identity SET folder_path = ? WHERE backup_id = ?",
                arguments: [key, backupID])
            if db.changesCount == 0 { throw ShelfStoreError.unknownBackupIdentity(backupID: backupID) }
            try db.execute(
                sql: "UPDATE project SET backup_id = ? WHERE folder_path = ?",
                arguments: [backupID, key])
        }
    }

    // MARK: - Snapshots

    @discardableResult
    public func record(_ snapshot: SnapshotRecord) async throws -> SnapshotRecord {
        // `snapshot` is captured by value and copied inside the write, because Swift 6 will not
        // let a `@Sendable` closure mutate a captured `var`.
        try await pool.write { db in
            var row = snapshot
            try row.insert(db)
            return row
        }
    }

    /// Newest first, which is the order the timeline draws them in (DESIGN.md §3.3).
    public func snapshots(backupID: String, destinationID: Int64? = nil) async throws -> [SnapshotRecord] {
        try await pool.read { db in
            if let destinationID {
                return try SnapshotRecord.fetchAll(
                    db,
                    sql: """
                        SELECT * FROM snapshot WHERE backup_id = ? AND destination_id = ?
                        ORDER BY created_at DESC, id DESC
                        """,
                    arguments: [backupID, destinationID])
            }
            return try SnapshotRecord.fetchAll(
                db,
                sql: "SELECT * FROM snapshot WHERE backup_id = ? ORDER BY created_at DESC, id DESC",
                arguments: [backupID])
        }
    }

    public func latestSnapshot(backupID: String, destinationID: Int64) async throws -> SnapshotRecord? {
        try await snapshots(backupID: backupID, destinationID: destinationID).first
    }

    /// Every snapshot on a destination, for the pruner.
    public func snapshots(destinationID: Int64) async throws -> [SnapshotRecord] {
        try await pool.read { db in
            try SnapshotRecord.fetchAll(
                db,
                sql: "SELECT * FROM snapshot WHERE destination_id = ? ORDER BY created_at",
                arguments: [destinationID])
        }
    }

    /// The newest confirmation per project, across every destination — the other half of
    /// `ProjectBackupFacts` (GitHub #59).
    ///
    /// `MAX(COALESCE(verified_at, created_at))` is `ProjectBackupFacts.lastConfirmed` written as
    /// SQL, so one definition of "confirmed" covers both the per-row and the whole-library path. A
    /// run that ends `unchanged` writes no new row and can only record "still identical, checked
    /// just now" by stamping `verified_at`, which is why the coalesce is that way round.
    ///
    /// Grouped in SQLite rather than by fetching every snapshot row: the Library asks this once to
    /// draw a table, and a project with a long history has a row per run per destination. The
    /// dates are `.datetime` columns, which GRDB stores as fixed-width `YYYY-MM-DD HH:MM:SS.SSS`,
    /// so SQLite's `MAX` over them is chronological. `latestConfirmationsAgreeWithLastConfirmed`
    /// pins that rather than leaving it to be assumed.
    ///
    /// **The newest across destinations, not the oldest.** The answer means "when was this last
    /// confirmed safe somewhere", which is what the column's time shows. Taking the oldest would
    /// mark a project changed whenever any one destination lagged — including unplugged ones — so
    /// "Back up N changed" would count projects already safe on the main drive. Saying *which*
    /// destinations hold it ("On NAS + cloud", DESIGN.md §3.1) needs a per-destination answer that
    /// `ProjectBackupFacts` has nowhere to put; tracked separately.
    public func latestConfirmations() async throws -> [String: Date] {
        try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: #"""
                    SELECT backup_id, MAX(COALESCE(verified_at, created_at)) AS confirmed
                    FROM snapshot
                    GROUP BY backup_id
                    """#)
            var confirmations: [String: Date] = [:]
            for row in rows {
                guard let backupID = String.fromDatabaseValue(row["backup_id"]),
                      let confirmed = Date.fromDatabaseValue(row["confirmed"])
                else { continue }
                confirmations[backupID] = confirmed
            }
            return confirmations
        }
    }

    /// Every project's backup identity, keyed by the folder it was minted for. Snapshots are filed
    /// under `backup_id`, so this is how a project row reaches its own backup history.
    ///
    /// The keys are as `adoptIdentity` stored them, which is `PathKey.normalise`d — trailing slash
    /// off, Unicode composed. A caller joining on a path from elsewhere has to normalise it too.
    public func identitiesByFolderPath() async throws -> [String: ProjectBackupIdentity] {
        try await pool.read { db in
            let identities = try ProjectBackupIdentity.fetchAll(
                db, sql: "SELECT * FROM project_backup_identity")
            return Dictionary(identities.map { ($0.folderPath, $0) }) { first, _ in first }
        }
    }

    public func markVerified(id: Int64, at date: Date = Date()) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE snapshot SET verified_at = ? WHERE id = ?",
                arguments: [date, id])
            if db.changesCount == 0 { throw ShelfStoreError.unknownSnapshot(id: id) }
        }
    }

    public func deleteSnapshot(id: Int64) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM snapshot WHERE id = ?", arguments: [id])
        }
    }

    // MARK: - Hash cache

    /// The cached digest for a file, but only when size and mtime still match exactly
    /// (DESIGN.md §5). A stale row is simply a miss; it is overwritten on the next `cache`.
    public func cachedHash(path: String, size: Int64, mtime: Double) async throws -> String? {
        let key = PathKey.normalise(path)
        return try await pool.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT sha256 FROM file_hash_cache WHERE path = ? AND size = ? AND mtime = ?",
                arguments: [key, size, mtime])
        }
    }

    public func cacheHash(
        path: String,
        size: Int64,
        mtime: Double,
        sha256: String,
        now: Date = Date()
    ) async throws {
        let key = PathKey.normalise(path)
        try await pool.write { db in
            try db.execute(
                sql: """
                    INSERT INTO file_hash_cache (path, size, mtime, sha256, hashed_at)
                    VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(path) DO UPDATE SET
                        size = excluded.size,
                        mtime = excluded.mtime,
                        sha256 = excluded.sha256,
                        hashed_at = excluded.hashed_at
                    """,
                arguments: [key, size, mtime, sha256, now])
        }
    }

    public func clearHashCache() async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM file_hash_cache")
        }
    }

    public func hashCacheCount() async throws -> Int {
        try await pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM file_hash_cache") ?? 0
        }
    }
}
