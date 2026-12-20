import Foundation
import GRDB

// MARK: - Status

/// The five statuses from DESIGN.md §3.1. Stored as text so the database stays readable.
public enum ProjectStatus: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    case idea
    case inProgress = "in_progress"
    case mixing
    case finished
    case archived

    public var displayName: String {
        switch self {
        case .idea: "Idea"
        case .inProgress: "In progress"
        case .mixing: "Mixing"
        case .finished: "Finished"
        case .archived: "Archived"
        }
    }
}

// MARK: - library_folder

public struct LibraryFolderRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "library_folder"

    public var id: Int64?
    public var path: String
    public var bookmark: Data?
    public var addedAt: Date

    public enum CodingKeys: String, CodingKey {
        case id, path, bookmark
        case addedAt = "added_at"
    }

    public init(id: Int64? = nil, path: String, bookmark: Data? = nil, addedAt: Date = Date()) {
        self.id = id
        self.path = path
        self.bookmark = bookmark
        self.addedAt = addedAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - project

public struct ProjectRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "project"

    public var id: Int64?
    public var folderPath: String
    public var displayName: String
    public var status: ProjectStatus
    public var rating: Int?
    public var notes: String
    public var createdAt: Date?
    public var lastModified: Date?
    public var currentSetID: Int64?
    /// True once the project has been archived to a destination (Phase 2); independent of `status`.
    public var archived: Bool

    public enum CodingKeys: String, CodingKey {
        case id, status, rating, notes, archived
        case folderPath = "folder_path"
        case displayName = "display_name"
        case createdAt = "created_at"
        case lastModified = "last_modified"
        case currentSetID = "current_set_id"
    }

    public init(
        id: Int64? = nil,
        folderPath: String,
        displayName: String,
        status: ProjectStatus = .idea,
        rating: Int? = nil,
        notes: String = "",
        createdAt: Date? = nil,
        lastModified: Date? = nil,
        currentSetID: Int64? = nil,
        archived: Bool = false
    ) {
        self.id = id
        self.folderPath = folderPath
        self.displayName = displayName
        self.status = status
        self.rating = rating
        self.notes = notes
        self.createdAt = createdAt
        self.lastModified = lastModified
        self.currentSetID = currentSetID
        self.archived = archived
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - todo

public struct TodoItem: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "todo"

    public var id: Int64?
    public var projectID: Int64
    public var text: String
    public var done: Bool
    public var position: Int

    public enum CodingKeys: String, CodingKey {
        case id, text, done, position
        case projectID = "project_id"
    }

    public init(id: Int64? = nil, projectID: Int64, text: String, done: Bool = false, position: Int = 0) {
        self.id = id
        self.projectID = projectID
        self.text = text
        self.done = done
        self.position = position
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - set_file

public struct SetFileRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "set_file"

    public var id: Int64?
    public var projectID: Int64
    public var path: String
    public var isBackup: Bool
    public var size: Int64
    /// Unix epoch seconds. Kept as a double, not a `Date`, because the scanner compares it
    /// byte-for-byte against the file's modification time to decide whether to re-parse.
    public var mtime: Double
    public var contentHash: String?
    public var liveVersion: String?
    public var tempo: Double?
    /// Display form, e.g. `4/4`.
    public var timeSig: String?
    /// 0 = C … 11 = B, from `ScaleInformation/Root`.
    public var keyRoot: Int?
    /// Live 12 scale index (DESIGN.md §4.3 table), nil when unknown.
    public var keyScale: Int?
    public var inKey: Bool
    public var trackCount: Int?
    public var sceneCount: Int?
    public var arrangementEndBeats: Double?
    public var parsedJSON: String?

    public enum CodingKeys: String, CodingKey {
        case id, path, size, mtime, tempo
        case projectID = "project_id"
        case isBackup = "is_backup"
        case contentHash = "content_hash"
        case liveVersion = "live_version"
        case timeSig = "time_sig"
        case keyRoot = "key_root"
        case keyScale = "key_scale"
        case inKey = "in_key"
        case trackCount = "track_count"
        case sceneCount = "scene_count"
        case arrangementEndBeats = "arrangement_end_beats"
        case parsedJSON = "parsed_json"
    }

    public init(
        id: Int64? = nil,
        projectID: Int64 = 0,
        path: String,
        isBackup: Bool = false,
        size: Int64 = 0,
        mtime: Double = 0,
        contentHash: String? = nil,
        liveVersion: String? = nil,
        tempo: Double? = nil,
        timeSig: String? = nil,
        keyRoot: Int? = nil,
        keyScale: Int? = nil,
        inKey: Bool = false,
        trackCount: Int? = nil,
        sceneCount: Int? = nil,
        arrangementEndBeats: Double? = nil,
        parsedJSON: String? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.path = path
        self.isBackup = isBackup
        self.size = size
        self.mtime = mtime
        self.contentHash = contentHash
        self.liveVersion = liveVersion
        self.tempo = tempo
        self.timeSig = timeSig
        self.keyRoot = keyRoot
        self.keyScale = keyScale
        self.inKey = inKey
        self.trackCount = trackCount
        self.sceneCount = sceneCount
        self.arrangementEndBeats = arrangementEndBeats
        self.parsedJSON = parsedJSON
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - sample_ref

public struct SampleRefRecord: ShelfRecord, Identifiable, Equatable {
    /// DESIGN.md §4.8 classification. Only `.missing` is a warning.
    public enum Status: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
        case inProject = "in_project"
        case library
        case pack
        case missing
        /// An empty sample slot: the `FileRef` names no file at all. Never warned about.
        case unspecified
    }

    public static let databaseTableName = "sample_ref"

    public var id: Int64?
    public var setID: Int64
    /// The absolute `Path` recorded in the `.als`, which may point at another Mac.
    public var path: String?
    public var relativePath: String?
    public var relativePathType: Int?
    /// Where the file was actually found, nil when missing.
    public var resolvedPath: String?
    public var status: Status
    public var originalSize: Int64?
    /// `OriginalCrc` is not a CRC-32 (DESIGN.md §11); stored opaquely.
    public var originalCrc: Int?

    public enum CodingKeys: String, CodingKey {
        case id, path, status
        case setID = "set_id"
        case relativePath = "relative_path"
        case relativePathType = "relative_path_type"
        case resolvedPath = "resolved_path"
        case originalSize = "original_size"
        case originalCrc = "original_crc"
    }

    public init(
        id: Int64? = nil,
        setID: Int64 = 0,
        path: String? = nil,
        relativePath: String? = nil,
        relativePathType: Int? = nil,
        resolvedPath: String? = nil,
        status: Status,
        originalSize: Int64? = nil,
        originalCrc: Int? = nil
    ) {
        self.id = id
        self.setID = setID
        self.path = path
        self.relativePath = relativePath
        self.relativePathType = relativePathType
        self.resolvedPath = resolvedPath
        self.status = status
        self.originalSize = originalSize
        self.originalCrc = originalCrc
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - plugin_use

public struct PluginUseRecord: ShelfRecord, Identifiable, Equatable {
    public enum Format: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
        case vst3
        case audioUnit = "au"
        case vst2

        public var displayName: String {
            switch self {
            case .vst3: "VST3"
            case .audioUnit: "AU"
            case .vst2: "VST2"
            }
        }
    }

    public static let databaseTableName = "plugin_use"

    public var id: Int64?
    public var setID: Int64
    public var format: Format
    public var name: String
    public var maker: String?
    /// VST3 `Uid`, or the AU four-char codes joined, or nil for VST2.
    public var uidOrCodes: String?
    public var count: Int
    public var trackNames: [String]

    public enum CodingKeys: String, CodingKey {
        case id
        case setID = "set_id"
        case format
        case name
        case maker
        case uidOrCodes = "uid_or_codes"
        case count
        case trackNames = "track_names_json"
    }

    public init(
        id: Int64? = nil,
        setID: Int64 = 0,
        format: Format,
        name: String,
        maker: String? = nil,
        uidOrCodes: String? = nil,
        count: Int = 1,
        trackNames: [String] = []
    ) {
        self.id = id
        self.setID = setID
        self.format = format
        self.name = name
        self.maker = maker
        self.uidOrCodes = uidOrCodes
        self.count = count
        self.trackNames = trackNames
    }

    // Hand-written so a NULL track_names_json reads back as no track names instead of throwing.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(Int64.self, forKey: .id)
        setID = try container.decode(Int64.self, forKey: .setID)
        format = try container.decode(Format.self, forKey: .format)
        name = try container.decode(String.self, forKey: .name)
        maker = try container.decodeIfPresent(String.self, forKey: .maker)
        uidOrCodes = try container.decodeIfPresent(String.self, forKey: .uidOrCodes)
        count = try container.decode(Int.self, forKey: .count)
        trackNames = try container.decodeIfPresent([String].self, forKey: .trackNames) ?? []
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - installed_plugin

public struct InstalledPluginRecord: ShelfRecord, Identifiable, Equatable {
    public typealias Format = PluginUseRecord.Format

    public static let databaseTableName = "installed_plugin"

    public var id: Int64?
    public var format: Format
    public var name: String
    public var maker: String?
    public var version: String?
    public var bundlePath: String?
    /// AU component codes, or the VST3 CID when one is known.
    public var codes: String?

    public enum CodingKeys: String, CodingKey {
        case id, format, name, maker, version, codes
        case bundlePath = "bundle_path"
    }

    public init(
        id: Int64? = nil,
        format: Format,
        name: String,
        maker: String? = nil,
        version: String? = nil,
        bundlePath: String? = nil,
        codes: String? = nil
    ) {
        self.id = id
        self.format = format
        self.name = name
        self.maker = maker
        self.version = version
        self.bundlePath = bundlePath
        self.codes = codes
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - bounce

public struct BounceRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "bounce"

    public var id: Int64?
    public var projectID: Int64
    public var path: String
    public var size: Int64
    /// Unix epoch seconds, see `SetFileRecord.mtime`.
    public var mtime: Double
    public var hash: String?
    public var duration: Double?
    public var sampleRate: Double?
    public var lufsI: Double?
    public var lufsStMax: Double?
    public var truePeak: Double?
    public var lra: Double?
    public var correlation: Double?
    public var peaksPath: String?
    public var listeningCopyPath: String?

    public enum CodingKeys: String, CodingKey {
        case id, path, size, mtime, hash, duration, lra, correlation
        case projectID = "project_id"
        case sampleRate = "sample_rate"
        case lufsI = "lufs_i"
        case lufsStMax = "lufs_st_max"
        case truePeak = "true_peak"
        case peaksPath = "peaks_path"
        case listeningCopyPath = "listening_copy_path"
    }

    public init(
        id: Int64? = nil,
        projectID: Int64 = 0,
        path: String,
        size: Int64 = 0,
        mtime: Double = 0,
        hash: String? = nil,
        duration: Double? = nil,
        sampleRate: Double? = nil,
        lufsI: Double? = nil,
        lufsStMax: Double? = nil,
        truePeak: Double? = nil,
        lra: Double? = nil,
        correlation: Double? = nil,
        peaksPath: String? = nil,
        listeningCopyPath: String? = nil
    ) {
        self.id = id
        self.projectID = projectID
        self.path = path
        self.size = size
        self.mtime = mtime
        self.hash = hash
        self.duration = duration
        self.sampleRate = sampleRate
        self.lufsI = lufsI
        self.lufsStMax = lufsStMax
        self.truePeak = truePeak
        self.lra = lra
        self.correlation = correlation
        self.peaksPath = peaksPath
        self.listeningCopyPath = listeningCopyPath
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

// MARK: - Derived values

/// A tag with the number of projects carrying it, for the library sidebar.
public struct TagCount: Sendable, Equatable, Identifiable {
    public var tag: String
    public var projectCount: Int

    public var id: String { tag }

    public init(tag: String, projectCount: Int) {
        self.tag = tag
        self.projectCount = projectCount
    }
}

/// Everything the user typed about a project: nothing here can be recovered by rescanning.
public struct ProjectUserData: Sendable, Equatable {
    public var status: ProjectStatus
    public var rating: Int?
    public var notes: String
    public var tags: [String]
    public var todos: [TodoItem]

    public init(
        status: ProjectStatus = .idea,
        rating: Int? = nil,
        notes: String = "",
        tags: [String] = [],
        todos: [TodoItem] = []
    ) {
        self.status = status
        self.rating = rating
        self.notes = notes
        self.tags = tags
        self.todos = todos
    }
}
