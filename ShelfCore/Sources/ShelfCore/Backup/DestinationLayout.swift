import Foundation

/// The fixed vocabulary Shelf writes inside a backup or archive destination (DESIGN.md §5),
/// the counterpart to `ProjectLayout` on the reading side.
///
/// Everything Shelf creates on a destination lives under a single `Shelf Backups/` folder, so a
/// destination is recognisably a plain folder the user can open, copy or delete wholesale
/// (principle 6). Nothing here knows about any particular kind of storage.
public enum DestinationLayout {
    /// The one folder name Shelf creates on the user's own drives. Changing it after a backup has
    /// run would strand every existing object, so it is spelled once, here.
    public static let storeFolderName = "Shelf Backups"
    public static let objectsFolderName = "objects"
    public static let snapshotsFolderName = "snapshots"
    public static let archivesFolderName = "archives"

    public static func storeFolder(in destination: URL) -> URL {
        destination.appendingPathComponent(storeFolderName, isDirectory: true)
    }

    public static func objectsFolder(in destination: URL) -> URL {
        storeFolder(in: destination).appendingPathComponent(objectsFolderName, isDirectory: true)
    }

    public static func snapshotsFolder(in destination: URL) -> URL {
        storeFolder(in: destination).appendingPathComponent(snapshotsFolderName, isDirectory: true)
    }

    public static func archivesFolder(in destination: URL) -> URL {
        storeFolder(in: destination).appendingPathComponent(archivesFolderName, isDirectory: true)
    }

    /// `<destination>/Shelf Backups/objects/ab/<sha256>` (DESIGN.md §5).
    ///
    /// The two-character shard keeps any one directory to roughly 1/256th of the objects, which
    /// matters on file systems that slow down with very wide directories. Returns `nil` rather
    /// than building a path from a value that is not a SHA-256 digest, so a mistyped or truncated
    /// hash can never address an object.
    public static func objectFile(forSHA256 hash: String, in destination: URL) -> URL? {
        guard isSHA256Hex(hash) else { return nil }
        return objectsFolder(in: destination)
            .appendingPathComponent(String(hash.prefix(2)), isDirectory: true)
            .appendingPathComponent(hash, isDirectory: false)
    }

    /// Lower-case hex, exactly 64 characters: the form `FileHash.sha256Hex` produces.
    ///
    /// Checked over UTF-8 bytes rather than `Character`s, so a 64-grapheme string of non-ASCII
    /// cannot satisfy the length test and then fail the content test inconsistently.
    public static func isSHA256Hex(_ hash: String) -> Bool {
        let bytes = hash.utf8
        guard bytes.count == 64 else { return false }
        return bytes.allSatisfy { byte in
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
        }
    }
}
