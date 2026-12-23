import Foundation
import GRDB

/// A timestamped note on a bounce's waveform (DESIGN.md §7, §9).
///
/// Belongs to a **bounce**, not to a project: "the vocal is late here" is about one mix at one
/// moment, and carrying it to the next bounce would leave it pointing at a timestamp that means
/// something else. A new bounce starts with a clean waveform.
public struct NotePinRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "note_pin"

    public var id: Int64?
    public var bounceID: Int64
    /// Seconds from the start of the bounce.
    public var seconds: Double
    public var text: String
    public var createdAt: Date

    public enum CodingKeys: String, CodingKey {
        case id, seconds, text
        case bounceID = "bounce_id"
        case createdAt = "created_at"
    }

    public init(
        id: Int64? = nil,
        bounceID: Int64,
        seconds: Double,
        text: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bounceID = bounceID
        self.seconds = seconds
        self.text = text
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Note pins, which are user data: nothing can regenerate them by rescanning.
public struct NotePinStore: Sendable {
    let database: ShelfDatabase
    var pool: DatabasePool { database.pool }

    public init(database: ShelfDatabase) {
        self.database = database
    }

    /// In playback order, which is also the order the numbered markers are drawn in.
    public func pins(bounceID: Int64) async throws -> [NotePinRecord] {
        try await pool.read { db in
            try NotePinRecord.fetchAll(
                db,
                sql: "SELECT * FROM note_pin WHERE bounce_id = ? ORDER BY seconds, id",
                arguments: [bounceID])
        }
    }

    /// Adds a pin.
    ///
    /// A negative time is clamped to zero rather than refused: a click at the very start of a
    /// waveform can land a pixel to the left of it, and losing the note over a rounding error
    /// would be worse than moving it a few milliseconds.
    @discardableResult
    public func addPin(
        bounceID: Int64,
        seconds: Double,
        text: String,
        duration: Double? = nil,
        now: Date = Date()
    ) async throws -> NotePinRecord {
        var at = max(0, seconds)
        if let duration, duration > 0 { at = min(at, duration) }
        let clamped = at
        return try await pool.write { db in
            var pin = NotePinRecord(
                bounceID: bounceID,
                seconds: clamped,
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                createdAt: now)
            try pin.insert(db)
            return pin
        }
    }

    public func updatePin(id: Int64, text: String) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE note_pin SET text = ? WHERE id = ?",
                arguments: [text.trimmingCharacters(in: .whitespacesAndNewlines), id])
            if db.changesCount == 0 { throw ShelfStoreError.unknownNotePin(id: id) }
        }
    }

    public func movePin(id: Int64, toSeconds seconds: Double) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE note_pin SET seconds = ? WHERE id = ?",
                arguments: [max(0, seconds), id])
            if db.changesCount == 0 { throw ShelfStoreError.unknownNotePin(id: id) }
        }
    }

    public func removePin(id: Int64) async throws {
        try await pool.write { db in
            try db.execute(sql: "DELETE FROM note_pin WHERE id = ?", arguments: [id])
        }
    }

    public func pinCount(bounceID: Int64) async throws -> Int {
        try await pool.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM note_pin WHERE bounce_id = ?",
                arguments: [bounceID]) ?? 0
        }
    }

    /// Every pin for a project's bounces, so the project page can show them without a query per
    /// bounce. Keyed by bounce id.
    public func pinsByBounce(projectID: Int64) async throws -> [Int64: [NotePinRecord]] {
        try await pool.read { db in
            let pins = try NotePinRecord.fetchAll(
                db,
                sql: """
                    SELECT n.* FROM note_pin n
                    JOIN bounce b ON b.id = n.bounce_id
                    WHERE b.project_id = ?
                    ORDER BY n.seconds, n.id
                    """,
                arguments: [projectID])
            return Dictionary(grouping: pins, by: \.bounceID)
        }
    }
}
