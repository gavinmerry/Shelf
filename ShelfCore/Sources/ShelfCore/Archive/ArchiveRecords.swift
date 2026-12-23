import Foundation
import GRDB

// MARK: - Errors

/// The archive tables' refusals. Separate from `ShelfStoreError` because the one interesting case
/// here is not "no such row" but a state machine saying no (`copyStateUnreachable`).
public enum ArchiveStoreError: Error, Equatable, Sendable {
    case unknownArchive(id: Int64)
    case unknownArchiveCopy(id: Int64)
    /// Principle 4 expressed as a type: a copy cannot be told it is `verified` from a state in
    /// which nothing has been read back off the destination. `pending → verified` is the move this
    /// exists to make impossible, because DESIGN.md §6.5 moves the original project folder to the
    /// Bin once every copy is verified.
    case copyStateUnreachable(from: ArchiveCopyState, to: ArchiveCopyState)
    /// An `ArchiveRecord` that has not been inserted yet, so there is no `archive_id` to hang a
    /// copy off.
    case archiveNotRecorded
}

extension ArchiveStoreError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .unknownArchive(let id):
            return "There is no archive \(id)."
        case .unknownArchiveCopy(let id):
            return "There is no archive copy \(id)."
        case .copyStateUnreachable(let from, let to):
            return "An archive copy cannot go from \(from.rawValue) to \(to.rawValue)."
        case .archiveNotRecorded:
            return "The archive has not been written to the database yet."
        }
    }
}

// MARK: - archive_copy.state

/// Where one destination's copy of the zip has got to (DESIGN.md §6.4).
///
/// The schema fixes the five spellings; the transitions are fixed here, and they are the safety
/// rail rather than bookkeeping. `verified` is reachable only from `copying`, `syncing` or itself —
/// the three states in which something has just read the bytes back — so no caller can mark a copy
/// verified without having done the reading (principle 4), and §6.5's Bin move cannot proceed on a
/// row that was merely created.
public enum ArchiveCopyState: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    /// The row exists, the copy has not started.
    case pending
    /// Bytes are being written to the destination.
    case copying
    /// Written and checked locally, but the destination is a folder the user filed as `cloud` and
    /// Shelf cannot see the upload. Never a failure: it means "do not count on this one yet".
    case syncing
    /// Re-read, hashed and read back as a zip (DESIGN.md §6.4).
    case verified
    /// Something is wrong with this copy and only another attempt will change that.
    case failed

    /// The badge in DESIGN.md §3.6's Archived list and §3.7's "Where it's stored".
    public var displayName: String {
        switch self {
        case .pending: "Waiting"
        case .copying: "Copying"
        case .syncing: "Syncing"
        case .verified: "Verified"
        case .failed: "Failed"
        }
    }

    /// The only state §6.5 may count when deciding whether the original can go to the Bin.
    public var isVerified: Bool { self == .verified }

    /// False while a run is still working on it, which is what a progress UI asks.
    public var isSettled: Bool {
        switch self {
        case .verified, .failed, .syncing: true
        case .pending, .copying: false
        }
    }

    /// Whether a row in this state may be moved to `next`.
    ///
    /// - `copying` is always allowed: every state may be retried.
    /// - `failed` is always allowed: a re-check of a copy that was verified a year ago may find bit
    ///   rot, and that has to be sayable.
    /// - `verified` and `syncing` require that the previous state was one where the bytes were
    ///   actually read — or `verified` itself, so a passing re-check can refresh the date.
    /// - `pending` is reachable only by inserting the row: nothing un-starts a copy.
    public func canMove(to next: ArchiveCopyState) -> Bool {
        switch next {
        case .pending: false
        case .copying, .failed: true
        case .syncing, .verified: self == .copying || self == .syncing || self == .verified
        }
    }
}

// MARK: - archive

/// One finished archive of one project: the zip, its checksum and the `ARCHIVE.txt` that went
/// inside it (DESIGN.md §6.3, §9).
///
/// The row outlives the project folder. §6.5 may move the original to the Bin, after which this is
/// the only record of what was archived, so `archiveTxt` keeps the whole manifest text rather than
/// a path to it: a text file inside a zip on a drive that is not plugged in cannot answer "which
/// plugins did this need?" while the user is standing in front of the Archive screen.
public struct ArchiveRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "archive"

    public var id: Int64?
    public var projectID: Int64
    /// `<Project> (archived YYYY-MM-DD).zip` — `ArchiveZipName.make`.
    public var zipName: String
    public var size: Int64
    /// SHA-256 of the zip itself. Every copy of it is checked against this (DESIGN.md §6.4).
    public var sha256: String
    public var createdAt: Date
    /// The rendered `ARCHIVE.txt`, kept whole. See the type's note above.
    public var archiveTxt: String?
    /// The headline Live version, chosen by `ArchiveManifest.headlineLiveVersion` (GitHub #34).
    public var liveVersion: String?
    /// Where the project folder was when it was archived, so clearing `project.folder_path` after
    /// the Bin move does not lose it (GitHub #38).
    public var originalFolderPath: String?

    public enum CodingKeys: String, CodingKey {
        case id, size, sha256
        case projectID = "project_id"
        case zipName = "zip_name"
        case createdAt = "created_at"
        case archiveTxt = "archive_txt"
        case liveVersion = "live_version"
        case originalFolderPath = "original_folder_path"
    }

    public init(
        id: Int64? = nil,
        projectID: Int64,
        zipName: String,
        size: Int64 = 0,
        sha256: String,
        createdAt: Date = Date(),
        archiveTxt: String? = nil,
        liveVersion: String? = nil,
        originalFolderPath: String? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.zipName = zipName
        self.size = size
        self.sha256 = sha256
        self.createdAt = createdAt
        self.archiveTxt = archiveTxt
        self.liveVersion = liveVersion
        self.originalFolderPath = originalFolderPath
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - archive_copy

/// One destination's copy of one archive, and how far it has got (DESIGN.md §6.4, §3.7).
public struct ArchiveCopyRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "archive_copy"

    public var id: Int64?
    public var archiveID: Int64
    /// Destinations are soft-deleted, so this always resolves — §3.7 keeps showing an archived
    /// project's copies for good.
    public var destinationID: Int64
    /// Relative to the destination's `Shelf Backups/`, the same convention as
    /// `SnapshotRecord.manifestPath`: remounting the drive somewhere else does not invalidate it.
    public var path: String
    public var state: ArchiveCopyState
    /// When this copy was *last* verified. Kept across a later failure, because "verified on 2 Nov,
    /// failed a re-check today" is the honest thing to show; the state says which it is now.
    public var verifiedAt: Date?
    /// Why it failed, or what it is waiting for. Sentence case, no trailing full stop — the house
    /// style of `RestoreReport.SkipReason.message`.
    public var message: String?

    public enum CodingKeys: String, CodingKey {
        case id, path, state, message
        case archiveID = "archive_id"
        case destinationID = "destination_id"
        case verifiedAt = "verified_at"
    }

    public init(
        id: Int64? = nil,
        archiveID: Int64,
        destinationID: Int64,
        path: String,
        state: ArchiveCopyState = .pending,
        verifiedAt: Date? = nil,
        message: String? = nil
    ) {
        self.id = id
        self.archiveID = archiveID
        self.destinationID = destinationID
        self.path = path
        self.state = state
        self.verifiedAt = verifiedAt
        self.message = message
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// Where the zip actually is, given the destination folder as it is mounted now.
    public func url(inDestinationAt destination: URL) -> URL {
        DestinationLayout.storeFolder(in: destination).appendingPathComponent(path)
    }
}

// MARK: - The store

/// The `archive` and `archive_copy` tables (DESIGN.md §6, §9).
///
/// Shaped like `DestinationStore` and `SnapshotStore`: one transaction per method, so the Archive
/// screen can call them straight from a button action.
///
/// Built directly from a `ShelfDatabase` rather than reached through an accessor on it, because
/// `ShelfDatabase` belongs to another unit of this phase.
public struct ArchiveStore: Sendable {
    let database: ShelfDatabase
    var pool: DatabasePool { database.pool }

    public init(database: ShelfDatabase) {
        self.database = database
    }

    // MARK: - Archives

    @discardableResult
    public func record(_ archive: ArchiveRecord) async throws -> ArchiveRecord {
        // Copied inside the write: Swift 6 will not let a `@Sendable` closure mutate a captured
        // `var` (the same note as `SnapshotStore.record`).
        try await pool.write { db in
            var row = archive
            try row.insert(db)
            return row
        }
    }

    public func archive(id: Int64) async throws -> ArchiveRecord? {
        try await pool.read { db in
            try ArchiveRecord.fetchOne(db, key: id)
        }
    }

    /// Newest first, which is the order DESIGN.md §3.6's Archived list draws them in.
    public func archives(projectID: Int64) async throws -> [ArchiveRecord] {
        try await pool.read { db in
            try ArchiveRecord.fetchAll(
                db,
                sql: "SELECT * FROM archive WHERE project_id = ? ORDER BY created_at DESC, id DESC",
                arguments: [projectID])
        }
    }

    public func latestArchive(projectID: Int64) async throws -> ArchiveRecord? {
        try await archives(projectID: projectID).first
    }

    // MARK: - Copies

    /// Starts (or restarts) one destination's copy, in `copying`.
    ///
    /// `verified_at` and `message` are cleared: a re-copy of a destination whose last attempt
    /// failed, or whose bytes were verified a year ago, has proved nothing yet. The row is keyed by
    /// (archive, destination) in the schema, so a retry updates rather than duplicating.
    @discardableResult
    public func beginCopy(
        archiveID: Int64,
        destinationID: Int64,
        path: String,
        state: ArchiveCopyState = .copying
    ) async throws -> ArchiveCopyRecord {
        try await pool.write { db in
            guard try ArchiveRecord.fetchOne(db, key: archiveID) != nil else {
                throw ArchiveStoreError.unknownArchive(id: archiveID)
            }
            try db.execute(
                sql: """
                    INSERT INTO archive_copy (archive_id, destination_id, path, state, verified_at, message)
                    VALUES (?, ?, ?, ?, NULL, NULL)
                    ON CONFLICT(archive_id, destination_id) DO UPDATE SET
                        path = excluded.path,
                        state = excluded.state,
                        verified_at = NULL,
                        message = NULL
                    """,
                arguments: [archiveID, destinationID, path, state.rawValue])
            guard let row = try ArchiveCopyRecord.fetchOne(
                db,
                sql: "SELECT * FROM archive_copy WHERE archive_id = ? AND destination_id = ?",
                arguments: [archiveID, destinationID])
            else {
                throw ShelfStoreError.upsertReturnedNoRow(table: ArchiveCopyRecord.databaseTableName)
            }
            return row
        }
    }

    /// Moves a copy to `state`, refusing a move `ArchiveCopyState.canMove` does not allow.
    ///
    /// The read and the write are one transaction, so two runs cannot both read `copying` and both
    /// decide they are allowed to write `verified`.
    @discardableResult
    public func setCopyState(
        _ state: ArchiveCopyState,
        id: Int64,
        message: String? = nil,
        now: Date = Date()
    ) async throws -> ArchiveCopyRecord {
        try await pool.write { db in
            guard let existing = try ArchiveCopyRecord.fetchOne(db, key: id) else {
                throw ArchiveStoreError.unknownArchiveCopy(id: id)
            }
            guard existing.state.canMove(to: state) else {
                throw ArchiveStoreError.copyStateUnreachable(from: existing.state, to: state)
            }
            var row = existing
            row.state = state
            row.message = message
            if state == .verified { row.verifiedAt = now }
            try row.update(db)
            return row
        }
    }

    /// Every destination's copy of one archive, in the order the destinations were added.
    public func copies(archiveID: Int64) async throws -> [ArchiveCopyRecord] {
        try await pool.read { db in
            try ArchiveCopyRecord.fetchAll(
                db,
                sql: """
                    SELECT archive_copy.* FROM archive_copy
                    JOIN destination ON destination.id = archive_copy.destination_id
                    WHERE archive_copy.archive_id = ?
                    ORDER BY destination.added_at, destination.id
                    """,
                arguments: [archiveID])
        }
    }

    public func copy(archiveID: Int64, destinationID: Int64) async throws -> ArchiveCopyRecord? {
        try await pool.read { db in
            try ArchiveCopyRecord.fetchOne(
                db,
                sql: "SELECT * FROM archive_copy WHERE archive_id = ? AND destination_id = ?",
                arguments: [archiveID, destinationID])
        }
    }

    /// DESIGN.md §6.5's gate: the original may only go to the Bin "once all copies are verified".
    ///
    /// False when there are no copies at all. An archive nobody has copied anywhere is the one case
    /// where "all of them are fine" is true by vacuum and catastrophic in practice.
    public func allCopiesVerified(archiveID: Int64) async throws -> Bool {
        try await pool.read { db in
            let total = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM archive_copy WHERE archive_id = ?",
                arguments: [archiveID]) ?? 0
            guard total > 0 else { return false }
            let verified = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM archive_copy WHERE archive_id = ? AND state = ?",
                arguments: [archiveID, ArchiveCopyState.verified.rawValue]) ?? 0
            return verified == total
        }
    }
}
