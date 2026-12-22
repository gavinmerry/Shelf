import Foundation

/// A file on disk Shelf found while scanning, with the two cheap facts every caller needs.
public struct DiscoveredFile: Sendable, Hashable {
    public let url: URL
    public let size: Int64
    public let modified: Date

    public init(url: URL, size: Int64, modified: Date) {
        self.url = url
        self.size = size
        self.modified = modified
    }

    /// File name without the extension.
    public var name: String { url.deletingPathExtension().lastPathComponent }
}

/// An `.als` the user saves and opens: in the project folder, not under `Backup/`.
public struct DiscoveredSet: Sendable, Hashable {
    public let file: DiscoveredFile

    public init(file: DiscoveredFile) { self.file = file }

    public var url: URL { file.url }
    public var name: String { file.name }
    public var size: Int64 { file.size }
    public var modified: Date { file.modified }
}

/// One of Live's own auto-backups from the project's `Backup/` folder.
public struct DiscoveredBackup: Sendable, Hashable {
    public let file: DiscoveredFile
    /// The set's name *at the time it was saved*. Never use it to group versions.
    public let setName: String
    /// `nil` when the file name does not carry Live's `[YYYY-MM-DD HHMMSS]` stamp.
    public let stamp: BackupStamp?

    public init(file: DiscoveredFile, setName: String, stamp: BackupStamp?) {
        self.file = file
        self.setName = setName
        self.stamp = stamp
    }

    public var url: URL { file.url }
    public var size: Int64 { file.size }
    public var modified: Date { file.modified }
}

/// An audio file exported into the project folder (DESIGN.md 4.9).
public struct DiscoveredBounce: Sendable, Hashable {
    public let file: DiscoveredFile

    public init(file: DiscoveredFile) { self.file = file }

    public var url: URL { file.url }
    /// File name including the extension, which is what the UI shows for a bounce.
    public var fileName: String { file.url.lastPathComponent }
    public var size: Int64 { file.size }
    public var modified: Date { file.modified }
}

/// A project folder and the `.als` files that belong to it.
public struct DiscoveredProject: Sendable, Hashable {
    public let folder: URL
    /// `true` when the folder holds an `Ableton Project Info/`; `false` when it was identified by
    /// DESIGN.md 4.1's fallback (the parent folder of an `.als` with no such ancestor).
    public let hasProjectInfoFolder: Bool
    /// Most recently modified first, so `currentSet` is `sets.first`.
    public let sets: [DiscoveredSet]
    /// Oldest first, ordered by the stamp in the file name rather than by mtime.
    public let backups: [DiscoveredBackup]
    /// Empty unless `ProjectScanner.Options.discoversBounces` was on.
    public let bounces: [DiscoveredBounce]

    public init(
        folder: URL,
        hasProjectInfoFolder: Bool,
        sets: [DiscoveredSet],
        backups: [DiscoveredBackup],
        bounces: [DiscoveredBounce]
    ) {
        self.folder = folder
        self.hasProjectInfoFolder = hasProjectInfoFolder
        self.sets = sets
        self.backups = backups
        self.bounces = bounces
    }

    public var name: String { folder.lastPathComponent }

    /// DESIGN.md 4.1: the most recently modified set.
    public var currentSet: DiscoveredSet? { sets.first }

    public var lastModified: Date? {
        let dates = sets.map(\.modified) + backups.map(\.modified)
        return dates.max()
    }
}

/// Emitted while a scan runs so a cold scan of a large library does not look hung.
public struct ScanProgress: Sendable {
    public let entriesVisited: Int
    public let projectsFound: Int
    public let setFilesFound: Int
    public let currentPath: String?
    public let isFinished: Bool

    public init(
        entriesVisited: Int,
        projectsFound: Int,
        setFilesFound: Int,
        currentPath: String?,
        isFinished: Bool
    ) {
        self.entriesVisited = entriesVisited
        self.projectsFound = projectsFound
        self.setFilesFound = setFilesFound
        self.currentPath = currentPath
        self.isFinished = isFinished
    }
}
