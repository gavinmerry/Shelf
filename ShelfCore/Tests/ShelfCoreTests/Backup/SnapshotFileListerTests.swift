import Foundation
import Testing
@testable import ShelfCore

@Suite("Deciding which files go into a snapshot")
struct SnapshotFileListerTests {
    // MARK: - Scratch tree

    /// A stand-in for a real project folder, covering every case the lister has to decide about.
    /// Built in a temp folder, never in `fixtures/` (principle 1 and DESIGN.md §12).
    ///
    /// ```
    /// Ableton Project Info/                    empty — this is what makes it a project (§4.1)
    /// Song.als
    /// Samples/Imported/kick.wav
    /// link.wav -> Samples/Imported/kick.wav    relative symlink
    /// readme.txt                               mode 0o444
    /// .MAKID/index.json                        another app's folder (principle 2)
    /// .DS_Store                                Finder window state
    /// Shelf Backups/objects/ab/<name>          a destination nested inside the project
    /// Backup/Song [2026-12-01 120000].als      Live's auto-save
    /// ```
    private func withProjectFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let root = try makeProjectFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        return try body(root)
    }

    private func makeProjectFolder() throws -> URL {
        let fileManager = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-lister-\(UUID().uuidString)", isDirectory: true)

        for folder in [
            "Ableton Project Info",
            "Samples/Imported",
            ".MAKID",
            "Shelf Backups/objects/ab",
            "Backup",
        ] {
            try fileManager.createDirectory(
                at: root.appendingPathComponent(folder, isDirectory: true),
                withIntermediateDirectories: true)
        }

        try write("set bytes", to: root.appendingPathComponent("Song.als"))
        try write("kick bytes", to: root.appendingPathComponent("Samples/Imported/kick.wav"))
        try write("notes", to: root.appendingPathComponent("readme.txt"))
        try write("{}", to: root.appendingPathComponent(".MAKID/index.json"))
        try write("finder", to: root.appendingPathComponent(".DS_Store"))
        try write("object", to: root.appendingPathComponent("Shelf Backups/objects/ab/stored"))
        try write("auto-save", to: root.appendingPathComponent("Backup/Song [2026-12-01 120000].als"))

        try fileManager.createSymbolicLink(
            atPath: root.appendingPathComponent("link.wav").path,
            withDestinationPath: "Samples/Imported/kick.wav")

        // Set rather than assumed: the mode `Data.write(to:)` lands on depends on the umask, and
        // these two values are what the mode assertions are about.
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: 0o644)],
            ofItemAtPath: root.appendingPathComponent("Song.als").path)
        // Last, so nothing else has to be written into a read-only tree afterwards.
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: 0o444)],
            ofItemAtPath: root.appendingPathComponent("readme.txt").path)
        return root
    }

    private func write(_ contents: String, to url: URL) throws {
        try Data(contents.utf8).write(to: url)
    }

    /// Named rather than hashed, so an exact-list assertion reads as a list.
    private static let stubHash: SnapshotFileLister.Hash = { "sha-\($0.lastPathComponent)" }

    private func labels(_ entries: [SnapshotManifest.Entry]) -> [String] {
        entries.map { "\($0.kind.rawValue) \($0.path)" }
    }

    private func entry(
        _ entries: [SnapshotManifest.Entry],
        _ path: String
    ) throws -> SnapshotManifest.Entry {
        try #require(entries.first { $0.path == path }, "no entry for \(path)")
    }

    // MARK: - The whole list

    @Test("Files, directories and symlinks, in path order, with nothing else")
    func theListIsExactlyWhatBelongsInASnapshot() throws {
        try withProjectFolder { root in
            let entries = try SnapshotFileLister(hash: Self.stubHash).list(projectFolder: root)

            #expect(labels(entries) == [
                "directory Ableton Project Info",
                "directory Backup",
                "file Backup/Song [2026-12-01 120000].als",
                "directory Samples",
                "directory Samples/Imported",
                "file Samples/Imported/kick.wav",
                "file Song.als",
                "symlink link.wav",
                "file readme.txt",
            ])
        }
    }

    /// `Ableton Project Info/` holds nothing in the real project and is what makes a folder a
    /// project under §4.1. A files-only manifest restores something Shelf no longer recognises.
    @Test func anEmptyDirectoryIsStillAnEntry() throws {
        try withProjectFolder { root in
            let entries = try SnapshotFileLister(hash: Self.stubHash).list(projectFolder: root)

            let info = try entry(entries, "Ableton Project Info")
            #expect(info.kind == .directory)
            #expect(info.sha256 == nil)
            #expect(info.size == nil)
            #expect(info.mode != nil)
        }
    }

    @Test("A symlink is recorded as its target, not followed")
    func aSymlinkIsRecordedRatherThanResolved() throws {
        try withProjectFolder { root in
            let entries = try SnapshotFileLister(hash: Self.stubHash).list(projectFolder: root)

            let link = try entry(entries, "link.wav")
            #expect(link.kind == .symlink)
            #expect(link.linkTarget == "Samples/Imported/kick.wav")
            // Following it would have produced the target's hash and turned the link into a copy.
            #expect(link.sha256 == nil)
            // macOS `chmod` follows a link, so a symlink's own bits are not reproducible.
            #expect(link.mode == nil)
        }
    }

    @Test("A read-only file keeps its mode, so it restores read-only")
    func posixPermissionsTravel() throws {
        try withProjectFolder { root in
            let entries = try SnapshotFileLister(hash: Self.stubHash).list(projectFolder: root)

            #expect(try entry(entries, "readme.txt").mode == 0o444)
            #expect(try entry(entries, "Song.als").mode == 0o644)
        }
    }

    @Test func filesCarryTheirSizeAndModificationTime() throws {
        try withProjectFolder { root in
            let entries = try SnapshotFileLister(hash: Self.stubHash).list(projectFolder: root)

            let set = try entry(entries, "Song.als")
            #expect(set.size == Int64("set bytes".utf8.count))
            #expect(set.sha256 == "sha-Song.als")
            let mtime = try #require(set.mtime)
            #expect(abs(mtime - Date().timeIntervalSince1970) < 60)
        }
    }

    // MARK: - What is skipped, and why

    /// Principle 2 from the other side: MAKID's folder is another app's bookkeeping, and
    /// `.DS_Store` is rewritten whenever a Finder window moves — it would make "changed since
    /// backup?" answer yes for a project nobody touched.
    @Test func dotFoldersAndDSStoreAreLeftOut() throws {
        try withProjectFolder { root in
            let entries = try SnapshotFileLister(hash: Self.stubHash).list(projectFolder: root)

            #expect(!entries.contains { $0.path.hasPrefix(".MAKID") })
            #expect(!entries.contains { $0.path == ".DS_Store" })
        }
    }

    /// `.DS_Store` stays out even when dot-entries are wanted, because the reason for skipping it
    /// is churn, not the leading dot.
    @Test func dsStoreIsSkippedEvenWithDotEntriesOn() throws {
        try withProjectFolder { root in
            let lister = SnapshotFileLister(
                options: .init(skipsDotEntries: false),
                hash: Self.stubHash)
            let entries = try lister.list(projectFolder: root)

            #expect(entries.contains { $0.path == ".MAKID/index.json" })
            #expect(!entries.contains { $0.path == ".DS_Store" })
        }
    }

    /// Without this the first snapshot copies the object store into itself, and every snapshot
    /// after that copies the copy.
    @Test func aDestinationNestedInTheProjectIsNeverPartOfIt() throws {
        try withProjectFolder { root in
            let recorder = HashedPaths()
            let lister = SnapshotFileLister(hash: { recorder.add($0.lastPathComponent); return "h" })

            let entries = try lister.list(projectFolder: root)

            #expect(!entries.contains { $0.path.hasPrefix(DestinationLayout.storeFolderName) })
            // Not merely dropped from the list afterwards: the folder is never descended into, so
            // an object store of 200k files costs nothing.
            #expect(!recorder.names.contains("stored"))
        }
    }

    // MARK: - Live's Backup folder

    /// Default on, unlike archives (§6): once Live rotates an auto-save out, those bytes exist
    /// nowhere else.
    @Test func livesBackupFolderIsIncludedByDefault() throws {
        try withProjectFolder { root in
            let entries = try SnapshotFileLister(hash: Self.stubHash).list(projectFolder: root)

            #expect(entries.contains { $0.path == "Backup/Song [2026-12-01 120000].als" })
        }
    }

    @Test func livesBackupFolderCanBeTurnedOff() throws {
        try withProjectFolder { root in
            let lister = SnapshotFileLister(
                options: .init(includesLiveBackupFolder: false),
                hash: Self.stubHash)
            let entries = try lister.list(projectFolder: root)

            // The folder itself goes too, not just its contents.
            #expect(!entries.contains { $0.path == ProjectLayout.backupFolderName })
            #expect(!entries.contains { $0.path.hasPrefix("\(ProjectLayout.backupFolderName)/") })
            #expect(entries.contains { $0.path == "Song.als" })
        }
    }

    // MARK: - Determinism

    /// §5's "skip a project if its file list matches the last snapshot" compares content digests,
    /// so an unchanged tree has to digest identically however the file system orders a directory.
    @Test func twoRunsOverAnUnchangedTreeAgreeOnTheContentDigest() throws {
        try withProjectFolder { root in
            let lister = SnapshotFileLister()

            let first = try manifest(root, lister)
            let second = try manifest(root, lister)

            #expect(first.entries.map(\.path) == second.entries.map(\.path))
            #expect(first.contentDigest() == second.contentDigest())
        }
    }

    /// Proves the mode is really in the manifest and not decoration: a `chmod` alone is a real
    /// difference a restore would otherwise lose.
    @Test func changingOnlyAFilesModeChangesTheDigest() throws {
        try withProjectFolder { root in
            let lister = SnapshotFileLister()
            let before = try manifest(root, lister).contentDigest()

            try FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: 0o600)],
                ofItemAtPath: root.appendingPathComponent("Song.als").path)

            #expect(try manifest(root, lister).contentDigest() != before)
        }
    }

    @Test func entriesComeBackSortedByPath() throws {
        try withProjectFolder { root in
            let entries = try SnapshotFileLister(hash: Self.stubHash).list(projectFolder: root)
            #expect(entries.map(\.path) == entries.map(\.path).sorted())
        }
    }

    private func manifest(_ root: URL, _ lister: SnapshotFileLister) throws -> SnapshotManifest {
        SnapshotManifest(
            backupID: "b1",
            projectPath: root.path,
            displayName: "Scratch",
            // Fixed, so the digest comparison cannot be passing for the wrong reason.
            createdAt: Date(timeIntervalSince1970: 0),
            entries: try lister.list(projectFolder: root))
    }

    // MARK: - Hashing

    /// The injected closure is the seam §5's "(path, size, mtime) → sha256" cache plugs into; the
    /// default has to agree with the object store's idea of a hash or nothing would dedup.
    @Test func theDefaultHashIsTheFilesSHA256() throws {
        try withProjectFolder { root in
            let entries = try SnapshotFileLister().list(projectFolder: root)

            #expect(try entry(entries, "Song.als").sha256
                == FileHash.sha256Hex(Data("set bytes".utf8)))
        }
    }

    @Test func onlyFilesAreHashed() throws {
        try withProjectFolder { root in
            let recorder = HashedPaths()
            let lister = SnapshotFileLister(hash: { recorder.add($0.lastPathComponent); return "h" })

            _ = try lister.list(projectFolder: root)

            #expect(recorder.names.sorted() == [
                "Song [2026-12-01 120000].als", "Song.als", "kick.wav", "readme.txt",
            ])
        }
    }

    /// A folder that cannot be read fails the run. A snapshot that silently omits a folder looks
    /// complete, restores incomplete, and then takes the real copy's place under retention.
    @Test func anUnreadableProjectFolderIsLoudRatherThanEmpty() throws {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-lister-absent-\(UUID().uuidString)", isDirectory: true)

        #expect(throws: SnapshotFileListerError.self) {
            try SnapshotFileLister().list(projectFolder: missing)
        }
    }

    // MARK: - Cancellation

    @Test func stopsWhenTheSurroundingTaskIsCancelled() async throws {
        let root = try makeProjectFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        let task = Task<[SnapshotManifest.Entry], Error> {
            while !Task.isCancelled { await Task.yield() }
            return try SnapshotFileLister().list(projectFolder: root)
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }
}

/// Records what the injected hash closure was asked for. A `@Sendable` closure cannot mutate a
/// captured `var`, so the mutation lives behind a lock instead.
private final class HashedPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var names: [String] {
        lock.withLock { storage }
    }

    func add(_ name: String) {
        lock.withLock { storage.append(name) }
    }
}
