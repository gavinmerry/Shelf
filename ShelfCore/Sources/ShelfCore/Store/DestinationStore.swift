import Foundation
import GRDB

/// Backup and archive destinations (DESIGN.md §3.3, §5, §9).
///
/// Every method is a single transaction, in the shape of `UserDataStore`, so the UI can call them
/// straight from a button action.
public struct DestinationStore: Sendable {
    let database: ShelfDatabase
    var pool: DatabasePool { database.pool }

    public init(database: ShelfDatabase) {
        self.database = database
    }

    // MARK: - Reading

    /// Live destinations, oldest first so the cards keep the order the user added them in.
    /// Removed rows are left out unless asked for.
    public func destinations(includingRemoved: Bool = false) async throws -> [DestinationRecord] {
        let sql = includingRemoved
            ? "SELECT * FROM destination ORDER BY added_at, id"
            : "SELECT * FROM destination WHERE removed_at IS NULL ORDER BY added_at, id"
        return try await pool.read { db in
            try DestinationRecord.fetchAll(db, sql: sql)
        }
    }

    /// Live destinations the user marked for backups (DESIGN.md §5).
    public func destinationsForBackups() async throws -> [DestinationRecord] {
        try await pool.read { db in
            try DestinationRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM destination
                    WHERE removed_at IS NULL AND use_for_backups = 1
                    ORDER BY added_at, id
                    """)
        }
    }

    /// Live destinations the user marked for archives (DESIGN.md §6).
    public func destinationsForArchives() async throws -> [DestinationRecord] {
        try await pool.read { db in
            try DestinationRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM destination
                    WHERE removed_at IS NULL AND use_for_archives = 1
                    ORDER BY added_at, id
                    """)
        }
    }

    /// Finds a destination whether or not it has been removed: history refers to removed rows.
    public func destination(id: Int64) async throws -> DestinationRecord? {
        try await pool.read { db in
            try DestinationRecord.fetchOne(db, key: id)
        }
    }

    /// The live destination at `path`, if there is one. Paths are compared after normalisation,
    /// so a trailing slash or a decomposed Unicode name still matches.
    public func destination(path: String) async throws -> DestinationRecord? {
        let key = PathKey.normalise(path)
        return try await pool.read { db in
            try DestinationRecord.fetchOne(
                db,
                sql: "SELECT * FROM destination WHERE removed_at IS NULL AND path = ?",
                arguments: [key])
        }
    }

    // MARK: - Writing

    /// Adds a destination.
    ///
    /// `path` is normalised before it is stored, so every later comparison — the policy, the
    /// snapshot engine, the scan's prune — is against the same string. Throws
    /// `ShelfStoreError.destinationPathInUse` rather than silently adopting an existing row,
    /// because the caller is about to create a `Shelf Backups/` store there.
    @discardableResult
    public func add(
        kind: DestinationKind,
        name: String,
        path: String,
        bookmark: Data? = nil,
        useForBackups: Bool = true,
        useForArchives: Bool = true,
        addedAt: Date = Date()
    ) async throws -> DestinationRecord {
        let key = PathKey.normalise(path)
        return try await pool.write { db in
            let existing = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM destination WHERE removed_at IS NULL AND path = ?",
                arguments: [key])
            if existing != nil {
                throw ShelfStoreError.destinationPathInUse(path: key)
            }
            var record = DestinationRecord(
                kind: kind,
                name: name,
                path: key,
                bookmark: bookmark,
                useForBackups: useForBackups,
                useForArchives: useForArchives,
                addedAt: addedAt)
            try record.insert(db)
            return record
        }
    }

    public func rename(_ name: String, id: Int64) async throws {
        try await update(id: id, sql: "UPDATE destination SET name = ? WHERE id = ?", name.databaseValue)
    }

    public func setRoles(useForBackups: Bool, useForArchives: Bool, id: Int64) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE destination SET use_for_backups = ?, use_for_archives = ? WHERE id = ?",
                arguments: [useForBackups, useForArchives, id])
            if db.changesCount == 0 { throw ShelfStoreError.unknownDestination(id: id) }
        }
    }

    /// Records that the folder moved. The caller decides whether a move is plausible; the store
    /// only refuses a path another live destination already holds.
    public func updatePath(_ path: String, bookmark: Data? = nil, id: Int64) async throws {
        let key = PathKey.normalise(path)
        try await pool.write { db in
            let clash = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM destination WHERE removed_at IS NULL AND path = ? AND id <> ?",
                arguments: [key, id])
            if clash != nil { throw ShelfStoreError.destinationPathInUse(path: key) }
            try db.execute(
                sql: "UPDATE destination SET path = ?, bookmark = ? WHERE id = ?",
                arguments: [key, bookmark, id])
            if db.changesCount == 0 { throw ShelfStoreError.unknownDestination(id: id) }
        }
    }

    /// Takes the destination out of the UI without deleting anything the history points at.
    ///
    /// Nothing on disk is touched: the user's `Shelf Backups/` folder stays exactly where it is,
    /// to be deleted by hand if they want the space back (principle 3).
    public func remove(id: Int64, at date: Date = Date()) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE destination SET removed_at = ? WHERE id = ? AND removed_at IS NULL",
                arguments: [date, id])
            if db.changesCount == 0 { throw ShelfStoreError.unknownDestination(id: id) }
        }
    }

    /// Brings a removed destination back, keeping its id so its snapshots and archive copies
    /// reattach. Fails if another live destination has taken the path in the meantime.
    ///
    /// Not called `restore`: in this app that word means putting a project back from a snapshot
    /// (DESIGN.md §5), and the two must not read alike.
    public func reinstate(id: Int64) async throws {
        try await pool.write { db in
            guard let record = try DestinationRecord.fetchOne(db, key: id) else {
                throw ShelfStoreError.unknownDestination(id: id)
            }
            let clash = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM destination WHERE removed_at IS NULL AND path = ? AND id <> ?",
                arguments: [record.path, id])
            if clash != nil { throw ShelfStoreError.destinationPathInUse(path: record.path) }
            try db.execute(sql: "UPDATE destination SET removed_at = NULL WHERE id = ?", arguments: [id])
        }
    }

    // MARK: - The policy's view of the database

    /// Everything `DestinationPolicy` needs to judge a candidate folder, read in one pass.
    public func policyContext(applicationSupportPath: String?) async throws -> DestinationPolicyContext {
        try await pool.read { db in
            DestinationPolicyContext(
                libraryFolderPaths: try String.fetchAll(db, sql: "SELECT path FROM library_folder"),
                projectFolderPaths: try String.fetchAll(db, sql: "SELECT folder_path FROM project"),
                destinationPaths: try String.fetchAll(
                    db,
                    sql: "SELECT path FROM destination WHERE removed_at IS NULL"),
                applicationSupportPath: applicationSupportPath)
        }
    }

    private func update(id: Int64, sql: String, _ value: DatabaseValue) async throws {
        try await pool.write { db in
            try db.execute(sql: sql, arguments: [value, id])
            if db.changesCount == 0 { throw ShelfStoreError.unknownDestination(id: id) }
        }
    }
}
