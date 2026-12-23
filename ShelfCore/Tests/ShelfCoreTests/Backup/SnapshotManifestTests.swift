import Foundation
import Testing
@testable import ShelfCore

@Suite("The snapshot manifest")
struct SnapshotManifestTests {
    private func manifest(entries: [SnapshotManifest.Entry]) -> SnapshotManifest {
        SnapshotManifest(
            backupID: "abc",
            projectPath: "/tmp/Night Bus Home",
            displayName: "Night Bus Home",
            createdAt: Date(timeIntervalSince1970: 1_797_986_971),
            entries: entries)
    }

    // MARK: - Round trip

    @Test func aManifestSurvivesEncodingAndDecoding() throws {
        let original = manifest(entries: [
            .init(path: "Night Bus Home.als", kind: .file, sha256: String(repeating: "a", count: 64),
                  size: 1234, mtime: 1_766_000_000, mode: 0o644),
            .init(path: "Ableton Project Info", kind: .directory, mode: 0o755),
            .init(path: "Samples/link.wav", kind: .symlink, linkTarget: "../elsewhere.wav"),
        ])

        let decoded = try SnapshotManifestFile.decode(try SnapshotManifestFile.encode(original))

        #expect(decoded == original)
    }

    /// `Ableton Project Info/` is empty in the real project and is what makes a folder a project
    /// under DESIGN.md §4.1. A files-only manifest restores something Shelf cannot recognise.
    @Test func anEmptyDirectoryIsCarried() throws {
        let original = manifest(entries: [.init(path: "Ableton Project Info", kind: .directory)])
        let decoded = try SnapshotManifestFile.decode(try SnapshotManifestFile.encode(original))

        #expect(decoded.entries.count == 1)
        #expect(decoded.entries[0].kind == .directory)
        #expect(decoded.fileEntries.isEmpty)
    }

    @Test func aSymlinkIsRecordedAsItsTargetRatherThanFollowed() throws {
        let original = manifest(entries: [
            .init(path: "Samples/loop.wav", kind: .symlink, linkTarget: "/Volumes/Library/loop.wav"),
        ])
        let decoded = try SnapshotManifestFile.decode(try SnapshotManifestFile.encode(original))

        #expect(decoded.entries[0].linkTarget == "/Volumes/Library/loop.wav")
        #expect(decoded.entries[0].sha256 == nil)
    }

    @Test func permissionBitsSurvive() throws {
        let original = manifest(entries: [
            .init(path: "readonly.als", kind: .file, sha256: String(repeating: "b", count: 64),
                  size: 1, mode: 0o444),
        ])
        let decoded = try SnapshotManifestFile.decode(try SnapshotManifestFile.encode(original))
        #expect(decoded.entries[0].mode == 0o444)
    }

    @Test func totalBytesCountsOnlyFiles() {
        let subject = manifest(entries: [
            .init(path: "a", kind: .file, size: 100),
            .init(path: "b", kind: .file, size: 23),
            .init(path: "d", kind: .directory),
            .init(path: "l", kind: .symlink, linkTarget: "a"),
        ])
        #expect(subject.totalBytes == 123)
    }

    // MARK: - Content digest

    /// DESIGN.md §5: "Skip a project if its file list matches the last snapshot." That comparison
    /// is this digest.
    @Test func theDigestIgnoresWhenTheSnapshotWasTaken() {
        let entries: [SnapshotManifest.Entry] = [
            .init(path: "a.als", kind: .file, sha256: String(repeating: "a", count: 64), size: 1),
        ]
        var early = manifest(entries: entries)
        var late = manifest(entries: entries)
        early.createdAt = Date(timeIntervalSince1970: 0)
        late.createdAt = Date(timeIntervalSince1970: 999_999)

        #expect(early.contentDigest() == late.contentDigest())
    }

    @Test func theDigestIgnoresTheOrderEntriesWereCollectedIn() {
        let one = SnapshotManifest.Entry(
            path: "a.als", kind: .file, sha256: String(repeating: "a", count: 64), size: 1)
        let two = SnapshotManifest.Entry(
            path: "b.als", kind: .file, sha256: String(repeating: "b", count: 64), size: 2)

        #expect(manifest(entries: [one, two]).contentDigest()
            == manifest(entries: [two, one]).contentDigest())
    }

    @Test func theDigestNoticesEveryKindOfChange() {
        let base = SnapshotManifest.Entry(
            path: "a.als", kind: .file, sha256: String(repeating: "a", count: 64), size: 1, mode: 0o644)
        let reference = manifest(entries: [base]).contentDigest()

        var renamed = base; renamed.path = "b.als"
        var rehashed = base; rehashed.sha256 = String(repeating: "c", count: 64)
        var resized = base; resized.size = 2
        var rechmodded = base; rechmodded.mode = 0o444

        for changed in [renamed, rehashed, resized, rechmodded] {
            #expect(manifest(entries: [changed]).contentDigest() != reference)
        }
    }

    /// A mode change or a retargeted symlink is a real difference even when every byte is the same.
    @Test func retargetingASymlinkChangesTheDigest() {
        let before = manifest(entries: [.init(path: "l", kind: .symlink, linkTarget: "a")])
        let after = manifest(entries: [.init(path: "l", kind: .symlink, linkTarget: "b")])
        #expect(before.contentDigest() != after.contentDigest())
    }

    /// Two entries must not be able to collide by running their fields together.
    @Test func theDigestCannotBeConfusedByFieldsRunningTogether() {
        let one = manifest(entries: [.init(path: "ab", kind: .directory), .init(path: "c", kind: .directory)])
        let two = manifest(entries: [.init(path: "a", kind: .directory), .init(path: "bc", kind: .directory)])
        #expect(one.contentDigest() != two.contentDigest())
    }

    // MARK: - File naming

    @Test func theStampSortsChronologicallyAndIsLegalEverywhere() {
        let earlier = SnapshotManifestFile.stamp(for: Date(timeIntervalSince1970: 1_797_986_971))
        let later = SnapshotManifestFile.stamp(for: Date(timeIntervalSince1970: 1_797_986_972))

        #expect(earlier == "20261223T004931Z")
        #expect(earlier < later)
        // No colon: illegal on exFAT and over SMB, which is why ISO-8601's time form is not used.
        #expect(!earlier.contains(":"))
        #expect(earlier.allSatisfy { $0.isASCII })
    }

    /// Always UTC, so stamps from two machines in different zones still sort against each other.
    @Test func theStampIsUTCWhateverTheMachinesTimeZoneIs() {
        // 00:30 on the 24th in Auckland is 11:30 UTC on the 23rd: the stamp must say the 23rd.
        let date = Date(timeIntervalSince1970: 1_798_025_400)
        #expect(SnapshotManifestFile.stamp(for: date) == "20261223T113000Z")
    }

    @Test func theRelativePathIsUnderSnapshots() {
        let path = SnapshotManifestFile.relativePath(backupID: "abc", stamp: "20261223T004931Z")
        #expect(path == "snapshots/abc/20261223T004931Z.json")
    }

    /// The pruner enumerates `snapshots/<id>/` and must ignore everything it did not write, while
    /// still failing loudly on a name that looks like a manifest and will not parse.
    @Test func onlyNamesThisWriterCouldHaveProducedCountAsManifests() {
        #expect(SnapshotManifestFile.isManifestFileName("20261223T004931Z.json"))

        for other in [
            "project.json",
            "20261223T004931Z.json.tmp",
            ".20261223T004931Z.json",
            "20261223T004931.json",          // no Z
            "2026122T004931Z.json",          // short date
            "20261223T00493Z.json",          // short time
            "2026122aT004931Z.json",         // not digits
            "20261223T004931Z.txt",
            "README.json",
            "",
        ] {
            #expect(!SnapshotManifestFile.isManifestFileName(other), "accepted \(other)")
        }
    }

    // MARK: - Versioning

    @Test func aManifestFromANewerShelfIsRefusedOutright() throws {
        var future = manifest(entries: [])
        future.version = SnapshotManifest.currentVersion + 1
        let data = try SnapshotManifestFile.encode(future)

        #expect(throws: SnapshotManifestError.versionTooNew(
            found: SnapshotManifest.currentVersion + 1,
            supported: SnapshotManifest.currentVersion)
        ) {
            try SnapshotManifestFile.decode(data)
        }
    }

    @Test func rubbishIsReportedAsUnreadableRatherThanCrashing() {
        #expect(throws: SnapshotManifestError.self) {
            try SnapshotManifestFile.decode(Data("not json at all".utf8))
        }
    }
}
