import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

@Suite("Restoring a snapshot into a new folder")
struct RestoreRunnerTests {
    private let utc = TimeZone(secondsFromGMT: 0)!
    /// 2 Nov 2026, 12:00 UTC — the `(restored 2 Nov)` in DESIGN.md §5.
    private let restoredOn = Date(timeIntervalSince1970: 1_793_620_800)

    // MARK: - Scratch world

    /// A project folder, the folder it sits in (where restores land), a destination, and a folder
    /// outside all of them that nothing is allowed to reach.
    private struct World {
        var root: URL
        var projects: URL
        var project: URL
        var destination: URL
        var outside: URL
    }

    private func withWorld<T>(_ body: (World) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-restore-\(UUID().uuidString)", isDirectory: true)
        let projects = root.appendingPathComponent("Projects", isDirectory: true)
        let project = projects.appendingPathComponent("Night Bus Home", isDirectory: true)
        let destination = root.appendingPathComponent("Backups", isDirectory: true)
        let outside = root.appendingPathComponent("Outside", isDirectory: true)
        let fileManager = FileManager()
        try fileManager.createDirectory(
            at: project.appendingPathComponent(ProjectLayout.projectInfoFolderName),
            withIntermediateDirectories: true)
        try fileManager.createDirectory(at: outside, withIntermediateDirectories: true)
        // The store folder, as a run of `SnapshotEngine` would have left it: a destination with no
        // `objects/` is one that is not mounted, which `restore` refuses outright.
        try fileManager.createDirectory(
            at: DestinationLayout.objectsFolder(in: destination), withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        return try body(World(
            root: root, projects: projects, project: project,
            destination: destination, outside: outside))
    }

    private func write(_ world: World, _ relative: String, _ contents: String) throws {
        let url = world.project.appendingPathComponent(relative)
        try FileManager().createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private func runner(
        _ world: World,
        verifyWritten: RestoreRunner.VerifyWritten = .standard,
        copyBytes: @escaping ObjectStore.Copier = ObjectStore.streamCopy
    ) -> RestoreRunner {
        RestoreRunner(
            store: ObjectStore(destination: world.destination, copyBytes: copyBytes),
            verifyWritten: verifyWritten)
    }

    /// Writes bytes the source does not contain: a volume that accepts a write and keeps something
    /// else. Injected for the same reason `ObjectStore`'s copier is — a closed write path gives a
    /// test no way to lose bytes in flight, which would leave the verification step decoration that
    /// could be deleted with every test still green.
    private static let losesBytes: ObjectStore.Copier = { _, destination in
        let data = Data("not the bytes that were asked for".utf8)
        try data.write(to: destination)
        return Int64(data.count)
    }

    /// Lists the project the way a backup run would and puts every object in the store, so a test
    /// restores from something a real snapshot could have produced.
    private func backUp(_ world: World, displayName: String = "Night Bus Home") throws -> SnapshotManifest {
        let entries = try SnapshotFileLister().list(projectFolder: world.project)
        let store = ObjectStore(destination: world.destination)
        for entry in entries where entry.kind == .file {
            let sha256 = try #require(entry.sha256)
            try store.put(
                contentsOf: world.project.appendingPathComponent(entry.path), expecting: sha256)
        }
        return manifest(world, entries, displayName: displayName)
    }

    private func manifest(
        _ world: World,
        _ entries: [SnapshotManifest.Entry],
        displayName: String = "Night Bus Home"
    ) -> SnapshotManifest {
        SnapshotManifest(
            backupID: "backup-1",
            projectPath: world.project.path(percentEncoded: false),
            displayName: displayName,
            createdAt: restoredOn.addingTimeInterval(-86_400),
            entries: entries)
    }

    /// Puts bytes in the store without a project to list, for the hand-written manifests below.
    @discardableResult
    private func putObject(_ world: World, _ contents: String) throws -> String {
        let data = Data(contents.utf8)
        let sha256 = FileHash.sha256Hex(data)
        let scratch = world.root.appendingPathComponent("scratch-\(UUID().uuidString)")
        try data.write(to: scratch)
        defer { try? FileManager().removeItem(at: scratch) }
        try ObjectStore(destination: world.destination).put(contentsOf: scratch, expecting: sha256)
        return sha256
    }

    @discardableResult
    private func restore(
        _ world: World,
        _ manifest: SnapshotManifest,
        into parent: URL? = nil,
        verifyWritten: RestoreRunner.VerifyWritten = .standard,
        copyBytes: @escaping ObjectStore.Copier = ObjectStore.streamCopy
    ) throws -> RestoreReport {
        try runner(world, verifyWritten: verifyWritten, copyBytes: copyBytes).restore(
            manifest,
            into: parent ?? world.projects,
            now: restoredOn,
            timeZone: utc)
    }

    /// Kind, size and content hash per path — a `TreeFingerprint` with the modification dates left
    /// out, which are compared separately and to the second: the manifest carries an mtime as a
    /// `Double` of epoch seconds, which cannot hold a nanosecond timestamp exactly.
    private func contents(_ fingerprint: TreeFingerprint) -> [String: String] {
        fingerprint.entries.mapValues {
            "\($0.kind.rawValue)|\($0.size.map(String.init) ?? "-")|\($0.contentHash ?? "-")"
        }
    }

    private func exists(_ url: URL) -> Bool {
        FileManager().fileExists(atPath: url.path(percentEncoded: false))
    }

    private func names(in folder: URL) -> Set<String> {
        Set((try? FileManager().contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? [])
    }

    // MARK: - The round trip

    @Test func aProjectComesBackAsItWentIn() throws {
        try withWorld { world in
            try write(world, "Night Bus Home.als", "<Ableton/>")
            try write(world, "Samples/Recorded/take.wav", "audio bytes")
            try write(world, "Samples/Processed/bounce.wav", "more audio bytes")
            // A relative symlink, recorded as its target and never followed.
            try FileManager().createSymbolicLink(
                atPath: world.project.appendingPathComponent("Samples/latest.wav")
                    .path(percentEncoded: false),
                withDestinationPath: "Recorded/take.wav")
            let before = try TreeFingerprint.read(world.project)
            let snapshot = try backUp(world)

            let report = try restore(world, snapshot)

            #expect(report.folderName == "Night Bus Home (restored 2 Nov)")
            #expect(report.isComplete)
            #expect(report.skipped.isEmpty)
            #expect(report.filesRestored == 3)
            #expect(report.symlinksRestored == 1)
            // `Ableton Project Info`, `Samples`, `Samples/Recorded`, `Samples/Processed`.
            #expect(report.directoriesRestored == 4)

            let after = try TreeFingerprint.read(report.folder)
            #expect(contents(after) == contents(before))
            for (path, original) in before.entries where original.kind != .symlink {
                let restored = try #require(after.entries[path], "\(path) is missing")
                #expect(abs(restored.modified.timeIntervalSince(original.modified)) < 1)
            }
        }
    }

    /// `Ableton Project Info/` is empty in the real project and is what makes a folder a project
    /// under DESIGN.md §4.1 — restore it as a file list and Shelf no longer recognises what it
    /// restored.
    @Test func anEmptyFolderSurvives() throws {
        try withWorld { world in
            try write(world, "Night Bus Home.als", "<Ableton/>")
            let snapshot = try backUp(world)

            let report = try restore(world, snapshot)

            let projectInfo = report.folder
                .appendingPathComponent(ProjectLayout.projectInfoFolderName, isDirectory: true)
            #expect(ProjectLayout.isDirectory(projectInfo))
            #expect(names(in: projectInfo).isEmpty)
        }
    }

    @Test func aReadOnlyFileRestoresReadOnly() throws {
        try withWorld { world in
            try write(world, "Night Bus Home.als", "<Ableton/>")
            let locked = world.project.appendingPathComponent("Night Bus Home.als")
            try FileManager().setAttributes(
                [.posixPermissions: NSNumber(value: 0o444)],
                ofItemAtPath: locked.path(percentEncoded: false))
            let snapshot = try backUp(world)

            let report = try restore(world, snapshot)

            let restored = report.folder.appendingPathComponent("Night Bus Home.als")
            let mode = try FileManager()
                .attributesOfItem(atPath: restored.path(percentEncoded: false))[.posixPermissions]
            #expect((mode as? NSNumber)?.uint16Value == 0o444)
        }
    }

    /// Principle 1, and the acceptance criterion in GitHub #28: a restore reads the destination and
    /// writes a new folder. The project it came from is not involved.
    @Test func theOriginalProjectIsNotTouched() throws {
        try withWorld { world in
            try write(world, "Night Bus Home.als", "<Ableton/>")
            try write(world, "Samples/Recorded/take.wav", "audio bytes")
            let snapshot = try backUp(world)
            let before = try TreeFingerprint.read(world.project)

            try restore(world, snapshot)

            #expect(try TreeFingerprint.read(world.project).differences(from: before).isEmpty)
        }
    }

    // MARK: - Nothing is overwritten (principle 3)

    @Test func restoringTwiceInOneDayMakesTwoFolders() throws {
        try withWorld { world in
            try write(world, "Night Bus Home.als", "<Ableton/>")
            let snapshot = try backUp(world)

            let first = try restore(world, snapshot)
            let beforeSecond = try TreeFingerprint.read(first.folder)
            let second = try restore(world, snapshot)

            #expect(first.folderName == "Night Bus Home (restored 2 Nov)")
            #expect(second.folderName == "Night Bus Home (restored 2 Nov) 2")
            #expect(exists(first.folder))
            #expect(exists(second.folder))
            // Not one byte of the first restore moved.
            #expect(try TreeFingerprint.read(first.folder).differences(from: beforeSecond).isEmpty)
            #expect(names(in: world.projects) == [
                "Night Bus Home",
                "Night Bus Home (restored 2 Nov)",
                "Night Bus Home (restored 2 Nov) 2",
            ])
        }
    }

    /// The manifest listing one path twice must not have the second entry land on the first.
    @Test func aPathListedTwiceIsRestoredOnce() throws {
        try withWorld { world in
            let keep = try putObject(world, "the real bytes")
            let other = try putObject(world, "different bytes")
            let snapshot = manifest(world, [
                SnapshotManifest.Entry(path: "take.wav", kind: .file, sha256: keep, size: 14),
                SnapshotManifest.Entry(path: "take.wav", kind: .file, sha256: other, size: 15),
            ])

            let report = try restore(world, snapshot)

            #expect(report.filesRestored == 1)
            #expect(report.skipped.map(\.reason) == [.alreadyRestored])
            let restored = report.folder.appendingPathComponent("take.wav")
            #expect(try Data(contentsOf: restored) == Data("the real bytes".utf8))
        }
    }

    // MARK: - The path-escape trap (GitHub #28)

    /// All three forms from the issue, checked at the component level: splitting a path into
    /// `[String]` is not by itself safe, because one component can carry separators.
    @Test func aComponentWithASeparatorIsNotAValidComponent() {
        #expect(RestoreRelativePath.verdict(forComponents: ["..", "escape.txt"])
            == .unsafe(component: ".."))
        #expect(RestoreRelativePath.verdict(forComponents: ["../../escape.als"])
            == .unsafe(component: "../../escape.als"))
        #expect(RestoreRelativePath.verdict(forComponents: ["a/b"])
            == .unsafe(component: "a/b"))
        #expect(RestoreRelativePath.verdict(forComponents: ["Samples", "take.wav"])
            == .safe(["Samples", "take.wav"]))
    }

    @Test func aPathIsRejectedWhateverShapeTheEscapeTakes() {
        for path in [
            "..", ".", "../escape.txt", "../../escape.als", "a/../../b", "/etc/passwd",
            "Samples/../../escape.wav", "", "a//b", "a/", "a/./b", "a:b", "a\u{0}b",
        ] {
            if case .safe(let components) = RestoreRelativePath.verdict(for: path) {
                Issue.record("\(path) was accepted as \(components)")
            }
        }
    }

    /// Unicode normalisation is settled the way `PathKey.normalise` settles it, because the
    /// manifest holds text and the volume holds whatever form it prefers.
    @Test func componentsArePrecomposed() {
        let decomposed = "Café/take.wav".decomposedStringWithCanonicalMapping
        #expect(RestoreRelativePath.verdict(for: decomposed) == .safe(["Café", "take.wav"]))
    }

    @Test func noEscapingPathIsEverWritten() throws {
        try withWorld { world in
            let sha256 = try putObject(world, "escaped")
            let snapshot = manifest(world, [
                SnapshotManifest.Entry(path: "../escape.txt", kind: .file, sha256: sha256, size: 7),
                SnapshotManifest.Entry(path: "../../escape.als", kind: .file, sha256: sha256, size: 7),
                SnapshotManifest.Entry(path: "/etc/passwd", kind: .file, sha256: sha256, size: 7),
                SnapshotManifest.Entry(path: "Samples/../../escape.wav", kind: .file, sha256: sha256, size: 7),
                SnapshotManifest.Entry(path: "a/b", kind: .file, sha256: sha256, size: 7),
            ])

            let report = try restore(world, snapshot)

            // `a/b` is a nested path, not an escape: it lands inside the folder.
            #expect(report.filesRestored == 1)
            #expect(exists(report.folder.appendingPathComponent("a/b")))
            #expect(report.skipped.count == 4)
            #expect(report.skipped.allSatisfy {
                if case .unsafePath = $0.reason { return true } else { return false }
            })
            #expect(!report.isComplete)

            // Nothing appeared anywhere above the restore folder.
            #expect(names(in: world.projects) == ["Night Bus Home", report.folderName])
            #expect(!names(in: world.root).contains("escape.als"))
            #expect(!names(in: world.root).contains("escape.wav"))
            #expect(names(in: world.outside).isEmpty)
        }
    }

    /// The escape that survives a per-component check: plant a symlink, then write "through" it.
    /// Only folders this run created are written into, so the second entry has nowhere to go.
    @Test func aManifestCannotPlantASymlinkAndThenWriteThroughIt() throws {
        try withWorld { world in
            let sha256 = try putObject(world, "escaped")
            let snapshot = manifest(world, [
                SnapshotManifest.Entry(
                    path: "Samples",
                    kind: .symlink,
                    linkTarget: world.outside.path(percentEncoded: false)),
                SnapshotManifest.Entry(
                    path: "Samples/escape.wav", kind: .file, sha256: sha256, size: 7),
            ])

            let report = try restore(world, snapshot)

            #expect(report.symlinksRestored == 1)
            #expect(report.filesRestored == 0)
            #expect(report.skipped.count == 1)
            #expect(report.skipped[0].path == "Samples/escape.wav")
            if case .parentFolderUnavailable = report.skipped[0].reason {} else {
                Issue.record("expected the parent folder to be refused, got \(report.skipped[0].reason)")
            }
            #expect(names(in: world.outside).isEmpty)
        }
    }

    // MARK: - What cannot be restored is reported, not written

    /// Pruned, or never written by an interrupted run.
    @Test func aMissingObjectIsNamedAndTheRestoreCarriesOn() throws {
        try withWorld { world in
            let present = try putObject(world, "present bytes")
            let absent = String(repeating: "ab", count: 32)
            let snapshot = manifest(world, [
                SnapshotManifest.Entry(path: "gone.wav", kind: .file, sha256: absent, size: 9),
                SnapshotManifest.Entry(path: "here.wav", kind: .file, sha256: present, size: 13),
            ])

            let report = try restore(world, snapshot)

            #expect(report.filesRestored == 1)
            #expect(report.skipped.map(\.path) == ["gone.wav"])
            #expect(report.skipped[0].reason == .objectMissing(sha256: absent))
            #expect(!report.isComplete)
            #expect(!exists(report.folder.appendingPathComponent("gone.wav")))
            #expect(exists(report.folder.appendingPathComponent("here.wav")))
        }
    }

    /// Bit rot, a truncated object, or a cloud folder with a placeholder where the file should be:
    /// `copyOut` verifies on the way out (principle 4), and the bytes must not reach the project.
    @Test func anObjectThatFailsItsHashIsNotWritten() throws {
        try withWorld { world in
            let sha256 = try putObject(world, "the real bytes")
            let store = ObjectStore(destination: world.destination)
            try Data("rotted".utf8).write(to: try store.objectFile(for: sha256))
            let snapshot = manifest(world, [
                SnapshotManifest.Entry(path: "take.wav", kind: .file, sha256: sha256, size: 14),
            ])

            let report = try restore(world, snapshot)

            #expect(report.filesRestored == 0)
            #expect(report.skipped.map(\.reason) == [.objectFailedVerification(sha256: sha256)])
            #expect(!exists(report.folder.appendingPathComponent("take.wav")))
            // And no half-written temp file left behind to be mistaken for the project's contents.
            #expect(names(in: report.folder).isEmpty)
        }
    }

    @Test func anEntryWithNothingToRestoreFromIsReported() throws {
        try withWorld { world in
            let snapshot = manifest(world, [
                SnapshotManifest.Entry(path: "no-hash.wav", kind: .file, size: 3),
                SnapshotManifest.Entry(path: "no-target", kind: .symlink),
            ])

            let report = try restore(world, snapshot)

            #expect(report.skipped.map(\.reason) == [.noContentHash, .noLinkTarget])
            #expect(names(in: report.folder).isEmpty)
        }
    }

    // MARK: - Reading back what was written (GitHub #42)

    /// Principle 4 on the way out. `copyOut` proves the object in the store is intact; only this
    /// proves the bytes reached the restore folder.
    @Test("A restore under the size limit re-reads every file it wrote, and says which")
    func aSmallRestoreVerifiesWhatItWrote() throws {
        try withWorld { world in
            try write(world, "Night Bus Home.als", "<Ableton/>")
            try write(world, "Samples/Recorded/take.wav", "audio bytes")
            let snapshot = try backUp(world)

            let report = try restore(world, snapshot)

            #expect(report.verifiedWrittenBytes)
            #expect(report.verifiedPaths.count == report.filesRestored)
            #expect(report.verifiedPaths.contains("Night Bus Home.als"))
            #expect(report.verifiedPaths.contains("Samples/Recorded/take.wav"))
            #expect(report.isComplete)
        }
    }

    /// The report has to distinguish "verified nothing" from "restored nothing", or "complete"
    /// means something different depending on a setting nobody can see.
    @Test("With verification off the report says so rather than showing an empty list")
    func verificationCanBeSwitchedOff() throws {
        try withWorld { world in
            try write(world, "Night Bus Home.als", "<Ableton/>")
            let snapshot = try backUp(world)

            let report = try restore(world, snapshot, verifyWritten: .never)

            #expect(!report.verifiedWrittenBytes)
            #expect(report.verifiedPaths.isEmpty)
            #expect(report.filesRestored == 1)
            #expect(report.isComplete)
        }
    }

    /// The default: on for a project small enough that reading it a third time is cheap, off for
    /// one where it is minutes.
    @Test("The size limit decides, from the manifest, before anything is written")
    func theSizeLimitDecidesPerRun() throws {
        try withWorld { world in
            try write(world, "Night Bus Home.als", "<Ableton/>")
            try write(world, "Samples/Recorded/take.wav", "audio bytes")
            let snapshot = try backUp(world)
            let total = snapshot.entries.reduce(Int64(0)) { $0 + ($1.size ?? 0) }

            let atTheLimit = try restore(
                world, snapshot, verifyWritten: .underTotalSize(total))
            let overIt = try restore(
                world, snapshot, verifyWritten: .underTotalSize(total - 1))

            #expect(atTheLimit.verifiedWrittenBytes)
            #expect(!overIt.verifiedWrittenBytes)
            #expect(RestoreRunner.VerifyWritten.standard == .underTotalSize(4_000_000_000))
        }
    }

    /// The failure the option exists for: the object in the store is perfect and the bytes that
    /// landed are not. Caught before the rename, so nothing wrong ever appears in the folder.
    @Test("A file whose bytes did not land is caught and never reaches the restore folder")
    func bytesThatDidNotLandAreCaught() throws {
        try withWorld { world in
            let sha256 = try putObject(world, "the real bytes")
            let snapshot = manifest(world, [
                SnapshotManifest.Entry(path: "take.wav", kind: .file, sha256: sha256, size: 14),
            ])

            let report = try restore(world, snapshot, copyBytes: Self.losesBytes)

            #expect(report.verifiedWrittenBytes)
            #expect(report.filesRestored == 0)
            #expect(report.verifiedPaths.isEmpty)
            #expect(report.skipped.map(\.reason)
                == [.writtenBytesFailedVerification(sha256: sha256)])
            #expect(!report.isComplete)
            // No file at the real path, and no temp file left to be mistaken for the project's.
            #expect(names(in: report.folder).isEmpty)
            #expect(report.skipped[0].reason.message.contains("not kept"))
        }
    }

    /// The other half of the same fact, and the honest cost of switching the option off: the same
    /// lost write goes unnoticed and the report calls the restore complete.
    @Test("With verification off, bytes that did not land are not noticed")
    func bytesThatDidNotLandAreMissedWithVerificationOff() throws {
        try withWorld { world in
            let sha256 = try putObject(world, "the real bytes")
            let snapshot = manifest(world, [
                SnapshotManifest.Entry(path: "take.wav", kind: .file, sha256: sha256, size: 14),
            ])

            let report = try restore(
                world, snapshot, verifyWritten: .never, copyBytes: Self.losesBytes)

            #expect(report.isComplete)
            #expect(report.filesRestored == 1)
            let restored = report.folder.appendingPathComponent("take.wav")
            #expect(try String(contentsOf: restored, encoding: .utf8) != "the real bytes")
        }
    }

    // MARK: - Failures that stop the run

    @Test func aDisconnectedDestinationFailsBeforeAnyFolderIsCreated() throws {
        try withWorld { world in
            let absent = ObjectStore(
                destination: world.root.appendingPathComponent("Not mounted", isDirectory: true))
            let snapshot = manifest(world, [
                SnapshotManifest.Entry(path: "take.wav", kind: .file, sha256: String(repeating: "a", count: 64), size: 1),
            ])

            #expect(throws: RestoreError.self) {
                try RestoreRunner(store: absent).restore(
                    snapshot, into: world.projects, now: restoredOn, timeZone: utc)
            }
            #expect(names(in: world.projects) == ["Night Bus Home"])
        }
    }

    @Test func restoringNextToAFolderThatIsNotThereFails() throws {
        try withWorld { world in
            let snapshot = manifest(world, [])
            let gone = world.root.appendingPathComponent("Moved to another Mac", isDirectory: true)

            #expect(throws: RestoreError.parentFolderMissing(path: PathKey.make(gone))) {
                try restore(world, snapshot, into: gone)
            }
        }
    }

    // MARK: - Naming

    /// A project that has been renamed since the snapshot restores under the name the user knows.
    @Test func theDisplayNameCanBeOverridden() throws {
        try withWorld { world in
            try write(world, "Night Bus Home.als", "<Ableton/>")
            let snapshot = try backUp(world)

            let report = try runner(world).restore(
                snapshot,
                into: world.projects,
                displayName: "Night Bus (old mix)",
                now: restoredOn,
                timeZone: utc)

            #expect(report.folderName == "Night Bus (old mix) (restored 2 Nov)")
        }
    }
}
