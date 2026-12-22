import Foundation

/// One `.als` file as found by a scan, with everything parsed out of it.
///
/// `setFile.id` and `setFile.projectID` are ignored on the way in: rows are matched on
/// (project, path) so set ids stay stable across rescans.
public struct SetScanInput: Sendable, Equatable {
    public var setFile: SetFileRecord
    public var samples: [SampleRefRecord]
    public var plugins: [PluginUseRecord]
    /// True when this set was re-parsed in this scan. When false the store keeps the existing
    /// sample_ref and plugin_use rows, so a scan can skip unchanged sets (DESIGN.md §4.1).
    public var contentParsed: Bool

    public init(
        setFile: SetFileRecord,
        samples: [SampleRefRecord] = [],
        plugins: [PluginUseRecord] = [],
        contentParsed: Bool = true
    ) {
        self.setFile = setFile
        self.samples = samples
        self.plugins = plugins
        self.contentParsed = contentParsed
    }
}

/// One project folder as found by a scan. Carries no user data: a rescan must never touch the
/// status, rating, notes, tags or to-dos of a project that already exists.
public struct ProjectScanInput: Sendable, Equatable {
    public var folderPath: String
    public var displayName: String
    public var createdAt: Date?
    public var lastModified: Date?
    /// Every set in the project folder, including those in `Backup/`.
    public var sets: [SetScanInput]
    /// The path of the current set (DESIGN.md §4.1: the most recently modified one).
    public var currentSetPath: String?
    public var bounces: [BounceRecord]

    public init(
        folderPath: String,
        displayName: String,
        createdAt: Date? = nil,
        lastModified: Date? = nil,
        sets: [SetScanInput] = [],
        currentSetPath: String? = nil,
        bounces: [BounceRecord] = []
    ) {
        self.folderPath = folderPath
        self.displayName = displayName
        self.createdAt = createdAt
        self.lastModified = lastModified
        self.sets = sets
        self.currentSetPath = currentSetPath
        self.bounces = bounces
    }
}

/// Identifies a set file well enough to decide whether it needs re-parsing.
public struct SetFingerprint: Sendable, Equatable {
    public var id: Int64
    public var size: Int64
    public var mtime: Double
    public var contentHash: String?

    public init(id: Int64, size: Int64, mtime: Double, contentHash: String?) {
        self.id = id
        self.size = size
        self.mtime = mtime
        self.contentHash = contentHash
    }
}
