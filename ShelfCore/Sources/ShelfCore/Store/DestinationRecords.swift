import Foundation
import GRDB

// MARK: - destination

/// The three Add buttons on Backups & health (DESIGN.md §3.3).
///
/// This is how the user filed the folder, not something Shelf detects: all three are plain folders
/// (principle 6) and nothing in the engine branches on the kind. It drives the card's icon, and the
/// preference for a local or network destination over a cloud one when restoring (DESIGN.md §6).
public enum DestinationKind: String, Codable, Sendable, CaseIterable, DatabaseValueConvertible {
    case external
    case network
    case cloud

    public var displayName: String {
        switch self {
        case .external: "External drive"
        case .network: "Network share"
        case .cloud: "Cloud sync folder"
        }
    }

    /// Lower is preferred when more than one destination holds the same archive (DESIGN.md §6:
    /// "pick the fastest reachable destination (prefer a local or network one over a cloud
    /// folder)"). A cloud folder is last because its bytes may still be uploading.
    public var restorePreference: Int {
        switch self {
        case .external: 0
        case .network: 1
        case .cloud: 2
        }
    }
}

/// A backup or archive destination: a folder, and what the user wants it used for (DESIGN.md §9).
///
/// Removal is soft (`removedAt`). `snapshot` and `archive_copy` will both point at this table, and
/// DESIGN.md §3.7 requires an archived project to keep showing "each destination's path and last
/// verified date" — so a row the user takes away must stay readable rather than cascade a hole
/// through the history.
public struct DestinationRecord: ShelfRecord, Identifiable, Equatable {
    public static let databaseTableName = "destination"

    public var id: Int64?
    public var kind: DestinationKind
    /// What the card shows. Defaults to the folder's name but the user can rename it.
    public var name: String
    public var path: String
    /// Unused while Shelf is unsandboxed, like `LibraryFolderRecord.bookmark`: a plain path is
    /// enough to reach the folder (DESIGN.md §2, "No sandbox for now"). Kept so a destination can
    /// be followed across a rename later without a migration.
    public var bookmark: Data?
    public var useForBackups: Bool
    public var useForArchives: Bool
    public var addedAt: Date
    /// Non-nil once the user removes it. Hidden from the UI, still joinable from history.
    public var removedAt: Date?

    public var isRemoved: Bool { removedAt != nil }

    public enum CodingKeys: String, CodingKey {
        case id, kind, name, path, bookmark
        case useForBackups = "use_for_backups"
        case useForArchives = "use_for_archives"
        case addedAt = "added_at"
        case removedAt = "removed_at"
    }

    public init(
        id: Int64? = nil,
        kind: DestinationKind,
        name: String,
        path: String,
        bookmark: Data? = nil,
        useForBackups: Bool = true,
        useForArchives: Bool = true,
        addedAt: Date = Date(),
        removedAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.path = path
        self.bookmark = bookmark
        self.useForBackups = useForBackups
        self.useForArchives = useForArchives
        self.addedAt = addedAt
        self.removedAt = removedAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
