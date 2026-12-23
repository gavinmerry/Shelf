import Foundation
import GRDB

/// What has been uploaded to SoundCloud (DESIGN.md §8, §9).
///
/// Keyed by the bounce's **content hash**, not its row id. §8 asks Shelf to "warn before uploading
/// a bounce whose hash is already uploaded", and the hash is the only identity that survives the
/// file being renamed, moved, re-scanned into a new row, or exported again byte-for-byte identical
/// — all of which happen routinely.
public struct SoundCloudUploadRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "soundcloud_upload"

    public var bounceHash: String
    public var trackID: Int64
    public var permalink: String?
    /// The link that lets somebody without an account hear a private track. Nil when SoundCloud
    /// has not given Shelf a secret token for it.
    public var secretLink: String?
    public var sharing: String
    public var uploadedAt: Date

    public var id: String { bounceHash }

    public enum CodingKeys: String, CodingKey {
        case bounceHash = "bounce_hash"
        case trackID = "track_id"
        case permalink
        case secretLink = "secret_link"
        case sharing
        case uploadedAt = "uploaded_at"
    }

    public init(
        bounceHash: String,
        trackID: Int64,
        permalink: String? = nil,
        secretLink: String? = nil,
        sharing: String = SoundCloudUpload.Sharing.private.rawValue,
        uploadedAt: Date = Date()
    ) {
        self.bounceHash = bounceHash
        self.trackID = trackID
        self.permalink = permalink
        self.secretLink = secretLink
        self.sharing = sharing
        self.uploadedAt = uploadedAt
    }

    public var isPrivate: Bool { sharing == SoundCloudUpload.Sharing.private.rawValue }

    /// What "Copy secret link" copies: the secret link for a private track, the plain permalink
    /// for a public one.
    public var shareableLink: String? {
        isPrivate ? (secretLink ?? permalink) : permalink
    }
}

public struct SoundCloudUploadStore: Sendable {
    let database: ShelfDatabase
    var pool: DatabasePool { database.pool }

    public init(database: ShelfDatabase) {
        self.database = database
    }

    public func upload(bounceHash: String) async throws -> SoundCloudUploadRecord? {
        try await pool.read { db in
            try SoundCloudUploadRecord.fetchOne(db, key: bounceHash)
        }
    }

    /// §8: "warn before uploading a bounce whose hash is already uploaded."
    public func existingUpload(forBounce bounce: BounceRecord) async throws -> SoundCloudUploadRecord? {
        guard let hash = bounce.hash else { return nil }
        return try await upload(bounceHash: hash)
    }

    @discardableResult
    public func record(_ upload: SoundCloudUploadRecord) async throws -> SoundCloudUploadRecord {
        try await pool.write { db in
            var row = upload
            // Re-uploading the same bytes replaces the row rather than failing: the newer track
            // is the one the user will want the link to.
            try row.upsert(db)
            return row
        }
    }

    /// Fills in a secret link discovered after the upload, which is the case when SoundCloud does
    /// not return the token on the upload response and Shelf has to fetch the track again.
    public func setSecretLink(_ link: String?, bounceHash: String) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE soundcloud_upload SET secret_link = ? WHERE bounce_hash = ?",
                arguments: [link, bounceHash])
            if db.changesCount == 0 {
                throw ShelfStoreError.unknownSoundCloudUpload(bounceHash: bounceHash)
            }
        }
    }

    public func forget(bounceHash: String) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "DELETE FROM soundcloud_upload WHERE bounce_hash = ?",
                arguments: [bounceHash])
        }
    }

    /// Uploads for a project's bounces, keyed by bounce id, for the project page's upload strip.
    public func uploadsByBounce(projectID: Int64) async throws -> [Int64: SoundCloudUploadRecord] {
        try await pool.read { db in
            var found: [Int64: SoundCloudUploadRecord] = [:]
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT b.id AS bounce_row_id, u.* FROM soundcloud_upload u
                    JOIN bounce b ON b.hash = u.bounce_hash
                    WHERE b.project_id = ?
                    """,
                arguments: [projectID])
            for row in rows {
                let bounceID: Int64 = row["bounce_row_id"]
                found[bounceID] = try SoundCloudUploadRecord(row: row)
            }
            return found
        }
    }

    public func uploadCount() async throws -> Int {
        try await pool.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM soundcloud_upload") ?? 0
        }
    }
}
