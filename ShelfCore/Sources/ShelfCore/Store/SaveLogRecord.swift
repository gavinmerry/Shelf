import Foundation
import GRDB

/// One save of one set, as Shelf noticed it (DESIGN.md §4.5, §9).
///
/// The point of the table is that it **outlives its source**. Live keeps a rolling `Backup/`
/// folder and deletes old entries, so a version history read from the files alone shrinks over
/// time. A `save_log` row is written the first time a set is parsed and stays afterwards.
///
/// Rows are keyed by `(project_id, content_hash)` so re-parsing a set — which happens on every
/// rescan — cannot append a duplicate. CLAUDE.md: versions are grouped by **project folder**, not
/// by set name, which is why the set name is a column rather than part of the key.
public struct SaveLogRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "save_log"

    public var id: Int64?
    public var projectID: Int64
    /// The file's name, e.g. `post_ben_ufo [2026-10-26 210033].als`.
    public var setName: String
    /// Unix epoch seconds, the same convention as `SetFileRecord.mtime`.
    public var mtime: Double
    public var contentHash: String
    public var size: Int64
    public var liveVersion: String?
    public var tempo: Double?
    public var trackCount: Int?
    public var sceneCount: Int?
    /// Distinct samples the set referenced, for §4.5's "11 → 10 samples" clause.
    public var uniqueSampleCount: Int?
    /// Plugin names as a JSON array, enough to say "removed Serum 2" without a join to a table
    /// whose rows are replaced on every rescan.
    public var pluginNames: [String]
    public var recordedAt: Date

    public enum CodingKeys: String, CodingKey {
        case id, mtime, size, tempo
        case projectID = "project_id"
        case setName = "set_name"
        case contentHash = "content_hash"
        case liveVersion = "live_version"
        case trackCount = "track_count"
        case sceneCount = "scene_count"
        case uniqueSampleCount = "unique_sample_count"
        case pluginNames = "plugins_json"
        case recordedAt = "recorded_at"
    }

    public init(
        id: Int64? = nil,
        projectID: Int64 = 0,
        setName: String,
        mtime: Double,
        contentHash: String,
        size: Int64 = 0,
        liveVersion: String? = nil,
        tempo: Double? = nil,
        trackCount: Int? = nil,
        sceneCount: Int? = nil,
        uniqueSampleCount: Int? = nil,
        pluginNames: [String] = [],
        recordedAt: Date = Date()
    ) {
        self.id = id
        self.projectID = projectID
        self.setName = setName
        self.mtime = mtime
        self.contentHash = contentHash
        self.size = size
        self.liveVersion = liveVersion
        self.tempo = tempo
        self.trackCount = trackCount
        self.sceneCount = sceneCount
        self.uniqueSampleCount = uniqueSampleCount
        self.pluginNames = pluginNames
        self.recordedAt = recordedAt
    }

    // Hand-written so a NULL plugins_json reads back as no plugins instead of throwing, the same
    // way `PluginUseRecord` handles its track names.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int64.self, forKey: .id)
        projectID = try container.decode(Int64.self, forKey: .projectID)
        setName = try container.decode(String.self, forKey: .setName)
        mtime = try container.decode(Double.self, forKey: .mtime)
        contentHash = try container.decode(String.self, forKey: .contentHash)
        size = try container.decode(Int64.self, forKey: .size)
        liveVersion = try container.decodeIfPresent(String.self, forKey: .liveVersion)
        tempo = try container.decodeIfPresent(Double.self, forKey: .tempo)
        trackCount = try container.decodeIfPresent(Int.self, forKey: .trackCount)
        sceneCount = try container.decodeIfPresent(Int.self, forKey: .sceneCount)
        uniqueSampleCount = try container.decodeIfPresent(Int.self, forKey: .uniqueSampleCount)
        pluginNames = try container.decodeIfPresent([String].self, forKey: .pluginNames) ?? []
        recordedAt = try container.decode(Date.self, forKey: .recordedAt)
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
