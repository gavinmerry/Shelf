import Foundation
import ShelfCore

/// A complete snapshot of a folder tree: every entry's relative path, kind, size, SHA-256 content
/// hash and modification date, dotfiles and dot-folders included.
///
/// This is the instrument behind DESIGN.md principle 1 ("projects are read-only"): take one before
/// the pipeline runs, one after, and `differences(from:)` names anything that moved.
///
/// It lives in `ShelfTestSupport` rather than beside the tests that first needed it so that
/// `ShelfPlatformTests` can hold the same thing to the zip and the destination probe — a full
/// archive run spans both targets, and the safety instrument has to reach across the same seam.
public struct TreeFingerprint: Sendable {
    public enum Kind: String, Sendable {
        case file
        case directory
        case symlink
    }

    public struct Entry: Sendable, Equatable {
        public var kind: Kind
        /// `nil` for a directory, whose size on disk says nothing about its contents.
        public var size: Int64?
        /// SHA-256 of a file's bytes, or of a symlink's destination path. `nil` for a directory.
        public var contentHash: String?
        public var modified: Date
    }

    public let root: URL
    public let entries: [String: Entry]

    public var paths: [String] { entries.keys.sorted() }

    public static func read(_ root: URL) throws -> TreeFingerprint {
        var entries: [String: Entry] = [:]
        try appendEntries(in: root, prefix: "", to: &entries)
        return TreeFingerprint(root: root, entries: entries)
    }

    private static func appendEntries(
        in directory: URL,
        prefix: String,
        to entries: inout [String: Entry]
    ) throws {
        let fileManager = FileManager()
        // `contentsOfDirectory(atPath:)` rather than an enumerator: it lists hidden entries, and the
        // fixture's `.MAKID/` is exactly the case this test exists to watch.
        for name in try fileManager.contentsOfDirectory(atPath: directory.path).sorted() {
            let url = directory.appendingPathComponent(name)
            let relativePath = prefix.isEmpty ? name : "\(prefix)/\(name)"
            let values = try url.resourceValues(forKeys: [
                .isSymbolicLinkKey,
                .isDirectoryKey,
                .contentModificationDateKey,
            ])
            let modified = values.contentModificationDate ?? .distantPast

            if values.isSymbolicLink == true {
                let destination = try fileManager.destinationOfSymbolicLink(atPath: url.path)
                let bytes = Data(destination.utf8)
                entries[relativePath] = Entry(
                    kind: .symlink,
                    size: Int64(bytes.count),
                    contentHash: TreeHash.sha256Hex(bytes),
                    modified: modified)
            } else if values.isDirectory == true {
                entries[relativePath] = Entry(
                    kind: .directory,
                    size: nil,
                    contentHash: nil,
                    modified: modified)
                try appendEntries(in: url, prefix: relativePath, to: &entries)
            } else {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                entries[relativePath] = Entry(
                    kind: .file,
                    size: Int64(data.count),
                    contentHash: TreeHash.sha256Hex(data),
                    modified: modified)
            }
        }
    }

    /// One line per change, each naming the path and what about it moved. Empty means the tree is
    /// byte-for-byte and timestamp-for-timestamp identical.
    public func differences(from previous: TreeFingerprint) -> [String] {
        var report: [String] = []

        for path in previous.paths where entries[path] == nil {
            report.append("removed \(previous.entries[path]!.kindAndSize): \(path)")
        }

        for path in paths {
            let after = entries[path]!
            guard let before = previous.entries[path] else {
                report.append("added \(after.kindAndSize): \(path)")
                continue
            }
            guard before.kind == after.kind else {
                report.append("\(path): became a \(after.kind.rawValue), was a \(before.kind.rawValue)")
                continue
            }
            if before.contentHash != after.contentHash || before.size != after.size {
                report.append("""
                    \(path): contents changed \
                    (sha256 \(Entry.shortened(before.contentHash)) → \(Entry.shortened(after.contentHash)), \
                    \(Entry.described(before.size)) → \(Entry.described(after.size)))
                    """)
            }
            if before.modified != after.modified {
                report.append("""
                    \(path): modification date changed \
                    (\(Entry.stamp(before.modified)) → \(Entry.stamp(after.modified)))
                    """)
            }
        }

        return report
    }
}

extension TreeFingerprint.Entry {
    public var kindAndSize: String {
        guard let size else { return kind.rawValue }
        return "\(kind.rawValue) of \(size) bytes"
    }

    static func shortened(_ hash: String?) -> String {
        guard let hash else { return "none" }
        return String(hash.prefix(12))
    }

    static func described(_ size: Int64?) -> String {
        guard let size else { return "no size" }
        return "\(size) bytes"
    }

    static func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

/// SHA-256 (FIPS 180-4). The implementation moved into `ShelfCore` itself when bounces started
/// being hashed for the analysis cache (DESIGN.md §4.9); `TreeFingerprintTests` still checks it
/// against the published vectors from here.
public enum TreeHash {
    public static func sha256Hex(_ message: Data) -> String {
        FileHash.sha256Hex(message)
    }
}
