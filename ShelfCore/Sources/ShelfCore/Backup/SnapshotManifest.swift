import Foundation

/// What one snapshot contains (DESIGN.md §5).
///
/// Written to `Shelf Backups/snapshots/<backup-id>/<stamp>.json`. The file list is the spec's
/// `{relative path, sha256, size, mtime}`, plus two things a files-only list cannot express:
///
/// - **Directories.** `Ableton Project Info/` is empty in the real project (`fixtures/README.md`)
///   and it is the folder that makes a folder a project under §4.1. Restore a files-only manifest
///   and Shelf no longer recognises what it restored.
/// - **Symlinks**, recorded as their target rather than followed, so a restore cannot silently
///   turn a link into a copy of whatever it pointed at.
///
/// POSIX modes travel too: a read-only project tree must restore read-only.
public struct SnapshotManifest: Codable, Sendable, Equatable {
    /// Bumped only for a change a previous build could not read. A manifest from a newer version
    /// is refused outright rather than half-understood.
    public static let currentVersion = 1

    public enum EntryKind: String, Codable, Sendable {
        case file
        case directory
        case symlink
    }

    public struct Entry: Codable, Sendable, Equatable {
        /// Project-relative, `/`-separated, never absolute and never containing `..`.
        public var path: String
        public var kind: EntryKind
        /// `nil` for a directory and a symlink.
        public var sha256: String?
        /// `nil` for a directory.
        public var size: Int64?
        /// Unix epoch seconds. `nil` when the file system did not report one.
        public var mtime: Double?
        /// POSIX permission bits, e.g. `0o644`. `nil` means "use the default for the kind".
        public var mode: UInt16?
        /// The link's destination, for `.symlink` only.
        public var linkTarget: String?
        /// Where a library sample came from, so a restore can say what it was (DESIGN.md §5's
        /// "also copy library samples" option). `nil` for files inside the project folder.
        public var sourcePath: String?

        public init(
            path: String,
            kind: EntryKind,
            sha256: String? = nil,
            size: Int64? = nil,
            mtime: Double? = nil,
            mode: UInt16? = nil,
            linkTarget: String? = nil,
            sourcePath: String? = nil
        ) {
            self.path = path
            self.kind = kind
            self.sha256 = sha256
            self.size = size
            self.mtime = mtime
            self.mode = mode
            self.linkTarget = linkTarget
            self.sourcePath = sourcePath
        }
    }

    public var version: Int
    public var backupID: String
    /// Where the project was when the snapshot was taken. Informational: a restore never writes here.
    public var projectPath: String
    public var displayName: String
    public var createdAt: Date
    public var entries: [Entry]

    public init(
        version: Int = SnapshotManifest.currentVersion,
        backupID: String,
        projectPath: String,
        displayName: String,
        createdAt: Date,
        entries: [Entry]
    ) {
        self.version = version
        self.backupID = backupID
        self.projectPath = projectPath
        self.displayName = displayName
        self.createdAt = createdAt
        self.entries = entries
    }

    public var fileEntries: [Entry] { entries.filter { $0.kind == .file } }

    public var totalBytes: Int64 {
        entries.reduce(0) { $0 + ($1.kind == .file ? ($1.size ?? 0) : 0) }
    }

    /// Identifies the *contents* of a snapshot, independent of when it was taken.
    ///
    /// DESIGN.md §5: "Skip a project if its file list matches the last snapshot." That comparison
    /// is this string, so it must cover everything a restore would reproduce — a mode change or a
    /// retargeted symlink is a real difference even when every byte is the same.
    public func contentDigest() -> String {
        var hasher = SHA256Hasher()
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            let line = [
                entry.path,
                entry.kind.rawValue,
                entry.sha256 ?? "-",
                entry.size.map(String.init) ?? "-",
                entry.mode.map { String($0, radix: 8) } ?? "-",
                entry.linkTarget ?? "-",
            ].joined(separator: "\u{1}")
            hasher.update(Data(line.utf8))
            hasher.update(Data([0x0a]))
        }
        return hasher.finalizeHex()
    }
}

// MARK: - On disk

public enum SnapshotManifestFile {
    /// `20261223T004931Z` — sorts chronologically as text, and uses no character that is illegal
    /// on exFAT or over SMB (a colon is, which rules out ISO-8601's time separator).
    public static func stamp(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let p = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ",
            p.year ?? 0, p.month ?? 0, p.day ?? 0, p.hour ?? 0, p.minute ?? 0, p.second ?? 0)
    }

    public static let fileExtension = "json"

    /// `snapshots/<backup-id>/<stamp>.json`, relative to `Shelf Backups/`.
    public static func relativePath(backupID: String, stamp: String) -> String {
        "\(DestinationLayout.snapshotsFolderName)/\(backupID)/\(stamp).\(fileExtension)"
    }

    /// True only for a name this writer could have produced. The pruner enumerates
    /// `snapshots/<id>/` and must ignore `project.json`, a `.tmp` left by an interrupted write and
    /// anything else it does not recognise — while still failing loudly on a name that matches
    /// and will not parse.
    public static func isManifestFileName(_ name: String) -> Bool {
        guard name.hasSuffix(".\(fileExtension)") else { return false }
        let stem = String(name.dropLast(fileExtension.count + 1))
        guard stem.count == 16, stem.hasSuffix("Z") else { return false }
        let digits = stem.dropLast().split(separator: "T")
        guard digits.count == 2, digits[0].count == 8, digits[1].count == 6 else { return false }
        return digits.allSatisfy { $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func encode(_ manifest: SnapshotManifest) throws -> Data {
        try encoder().encode(manifest)
    }

    /// Refuses a manifest written by a newer Shelf rather than reading half of it.
    public static func decode(_ data: Data) throws -> SnapshotManifest {
        let manifest: SnapshotManifest
        do {
            manifest = try decoder().decode(SnapshotManifest.self, from: data)
        } catch {
            throw SnapshotManifestError.unreadable(underlying: String(describing: error))
        }
        guard manifest.version <= SnapshotManifest.currentVersion else {
            throw SnapshotManifestError.versionTooNew(
                found: manifest.version,
                supported: SnapshotManifest.currentVersion)
        }
        return manifest
    }
}

public enum SnapshotManifestError: Error, Equatable, Sendable {
    case versionTooNew(found: Int, supported: Int)
    case unreadable(underlying: String)
}
