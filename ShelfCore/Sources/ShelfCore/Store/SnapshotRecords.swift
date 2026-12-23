import Foundation
import GRDB

// MARK: - project_backup_identity

/// The durable name for "this project" as far as backups are concerned (DESIGN.md §5).
///
/// Snapshots are filed under this id, not under `project.id`. A `project` row is keyed by
/// `folder_path` and the scan's upsert mints a new row whenever a folder moves, so hanging a
/// backup history off the rowid would orphan it on a rename and destroy it on a delete. This table
/// has no foreign key to `project` for exactly that reason.
public struct ProjectBackupIdentity: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "project_backup_identity"

    /// A UUID string. Also the folder name under `Shelf Backups/snapshots/`, so it has to be safe
    /// on every file system a destination might be.
    public var backupID: String
    public var folderPath: String
    /// Carried so a destination can be read on a Mac whose database knows nothing about it.
    public var displayName: String
    public var createdAt: Date

    public var id: String { backupID }

    public enum CodingKeys: String, CodingKey {
        case backupID = "backup_id"
        case folderPath = "folder_path"
        case displayName = "display_name"
        case createdAt = "created_at"
    }

    public init(
        backupID: String,
        folderPath: String,
        displayName: String,
        createdAt: Date = Date()
    ) {
        self.backupID = backupID
        self.folderPath = folderPath
        self.displayName = displayName
        self.createdAt = createdAt
    }
}

// MARK: - snapshot

/// One completed backup run for one project to one destination (DESIGN.md §5, §9).
public struct SnapshotRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "snapshot"

    public var id: Int64?
    public var backupID: String
    public var destinationID: Int64
    public var createdAt: Date
    /// Relative to the destination's `Shelf Backups/`, so moving the drive or remounting it
    /// somewhere else does not invalidate the row.
    public var manifestPath: String
    public var fileCount: Int
    /// Every byte the snapshot covers, including files already in the object store.
    public var bytesTotal: Int64
    /// Only the bytes this run actually wrote — what the timeline shows as "+38 MB new".
    public var bytesAdded: Int64
    /// Digest of the manifest's file list, so "nothing changed since the last snapshot" is one
    /// string comparison rather than a walk.
    public var contentDigest: String
    public var verifiedAt: Date?

    public enum CodingKeys: String, CodingKey {
        case id
        case backupID = "backup_id"
        case destinationID = "destination_id"
        case createdAt = "created_at"
        case manifestPath = "manifest_path"
        case fileCount = "file_count"
        case bytesTotal = "bytes_total"
        case bytesAdded = "bytes_added"
        case contentDigest = "content_digest"
        case verifiedAt = "verified_at"
    }

    public init(
        id: Int64? = nil,
        backupID: String,
        destinationID: Int64,
        createdAt: Date = Date(),
        manifestPath: String,
        fileCount: Int = 0,
        bytesTotal: Int64 = 0,
        bytesAdded: Int64 = 0,
        contentDigest: String,
        verifiedAt: Date? = nil
    ) {
        self.id = id
        self.backupID = backupID
        self.destinationID = destinationID
        self.createdAt = createdAt
        self.manifestPath = manifestPath
        self.fileCount = fileCount
        self.bytesTotal = bytesTotal
        self.bytesAdded = bytesAdded
        self.contentDigest = contentDigest
        self.verifiedAt = verifiedAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - file_hash_cache

/// Keyed by (path, size, mtime) per DESIGN.md §5, so an unchanged file is never re-hashed.
///
/// Lives in Shelf's own database, never beside the file it describes (principle 2).
public struct FileHashCacheEntry: ShelfRecord, Equatable {
    public static let databaseTableName = "file_hash_cache"

    public var path: String
    public var size: Int64
    /// Unix epoch seconds, compared exactly — the same convention as `SetFileRecord.mtime`.
    public var mtime: Double
    public var sha256: String
    public var hashedAt: Date

    public enum CodingKeys: String, CodingKey {
        case path, size, mtime, sha256
        case hashedAt = "hashed_at"
    }

    public init(path: String, size: Int64, mtime: Double, sha256: String, hashedAt: Date = Date()) {
        self.path = path
        self.size = size
        self.mtime = mtime
        self.sha256 = sha256
        self.hashedAt = hashedAt
    }
}
