import Foundation
import Testing
@testable import ShelfCore

@Suite("What Shelf writes inside a destination")
struct DestinationLayoutTests {
    private let destination = URL(fileURLWithPath: "/Volumes/T7/Backups")
    private let hash = String(repeating: "ab", count: 32)

    /// The literal paths from DESIGN.md §5. These end up on the user's own drives, so they are
    /// pinned rather than left to a helper's taste.
    @Test func theFolderNamesAreTheOnesInTheSpec() {
        #expect(DestinationLayout.storeFolderName == "Shelf Backups")
        #expect(
            DestinationLayout.storeFolder(in: destination).path
                == "/Volumes/T7/Backups/Shelf Backups")
        #expect(
            DestinationLayout.objectsFolder(in: destination).path
                == "/Volumes/T7/Backups/Shelf Backups/objects")
        #expect(
            DestinationLayout.snapshotsFolder(in: destination).path
                == "/Volumes/T7/Backups/Shelf Backups/snapshots")
        #expect(
            DestinationLayout.archivesFolder(in: destination).path
                == "/Volumes/T7/Backups/Shelf Backups/archives")
    }

    @Test func anObjectIsShardedByItsFirstTwoCharacters() throws {
        let url = try #require(DestinationLayout.objectFile(forSHA256: hash, in: destination))
        #expect(url.path == "/Volumes/T7/Backups/Shelf Backups/objects/ab/\(hash)")
        #expect(url.deletingLastPathComponent().lastPathComponent == "ab")
    }

    @Test func theShardFollowsTheHashRatherThanBeingLiteral() throws {
        let other = String(repeating: "0", count: 63) + "f"
        let url = try #require(DestinationLayout.objectFile(forSHA256: other, in: destination))
        #expect(url.deletingLastPathComponent().lastPathComponent == "00")
        #expect(url.lastPathComponent == other)
    }

    /// A truncated or mistyped hash must not address an object at all, rather than addressing the
    /// wrong one.
    @Test func onlyARealSHA256AddressesAnObject() {
        for bad in [
            "",
            String(repeating: "a", count: 63),
            String(repeating: "a", count: 65),
            String(repeating: "A", count: 64),      // upper case is not what FileHash emits
            String(repeating: "g", count: 64),      // not hex
            "../../../etc/passwd",
            String(repeating: "a", count: 32) + "/" + String(repeating: "b", count: 31),
        ] {
            #expect(
                DestinationLayout.objectFile(forSHA256: bad, in: destination) == nil,
                "accepted \(bad.isEmpty ? "<empty>" : bad)")
            #expect(!DestinationLayout.isSHA256Hex(bad))
        }
    }

    @Test func theHashOfRealBytesIsAccepted() throws {
        let digest = FileHash.sha256Hex(Data("hello".utf8))
        #expect(DestinationLayout.isSHA256Hex(digest))
        let url = try #require(DestinationLayout.objectFile(forSHA256: digest, in: destination))
        #expect(url.lastPathComponent == digest)
    }
}
