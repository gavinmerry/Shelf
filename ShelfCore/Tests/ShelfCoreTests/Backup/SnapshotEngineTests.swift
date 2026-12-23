import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

@Suite("Taking a snapshot")
struct SnapshotEngineTests {
    // MARK: - Scratch world

    /// A project folder and a destination folder, both thrown away afterwards. The destination is
    /// deliberately outside the project (`DestinationPolicy` refuses the other arrangement).
    private struct World {
        var root: URL
        var project: URL
        var destination: URL
    }

    private func withWorld<T>(_ body: (World) async throws -> T) async throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-snapshot-\(UUID().uuidString)", isDirectory: true)
        let project = root.appendingPathComponent("Projects/Night Bus Home", isDirectory: true)
        let destination = root.appendingPathComponent("Backups", isDirectory: true)
        let fileManager = FileManager()
        try fileManager.createDirectory(
            at: project.appendingPathComponent("Ableton Project Info"),
            withIntermediateDirectories: true)
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }
        return try await body(World(root: root, project: project, destination: destination))
    }

    private func write(_ world: World, _ relative: String, _ contents: String) throws {
        let url = world.project.appendingPathComponent(relative)
        try FileManager().createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    /// A clock the fake sleeper drives forward, so the settle loop terminates without real waiting.
    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ start: Date) { value = start }
        var now: Date { lock.lock(); defer { lock.unlock() }; return value }
        func advance(_ seconds: TimeInterval) {
            lock.lock(); defer { lock.unlock() }; value = value.addingTimeInterval(seconds)
        }
    }

    private func engine(_ database: ShelfDatabase) -> SnapshotEngine {
        SnapshotEngine(database: database)
    }

    /// Runs a snapshot with time that moves but files that do not, so sets settle immediately.
    private func run(
        _ engine: SnapshotEngine,
        _ world: World,
        at stamp: Date,
        name: String = "Night Bus Home"
    ) async throws -> SnapshotOutcome {
        let clock = TestClock(stamp)
        let destination = try await destinationRecord(engine, world)
        return try await engine.snapshot(
            projectFolder: world.project,
            displayName: name,
            to: destination,
            now: stamp,
            sleep: { seconds in clock.advance(seconds) },
            clock: { clock.now })
    }

    private func destinationRecord(_ engine: SnapshotEngine, _ world: World) async throws -> DestinationRecord {
        if let existing = try await engine.database.destinations.destination(path: world.destination.path) {
            return existing
        }
        return try await engine.database.destinations.add(
            kind: .external, name: "T7", path: world.destination.path)
    }

    // MARK: - A first run

    @Test func aFirstSnapshotWritesObjectsAManifestAndARow() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                try write(world, "Samples/Recorded/take.wav", "audio bytes")
                let subject = engine(database)

                let outcome = try await run(subject, world, at: Date(timeIntervalSince1970: 1_797_986_971))

                #expect(outcome.wroteSomething)
                #expect(outcome.fileCount == 2)
                #expect(outcome.bytesAdded > 0)
                #expect(outcome.manifestPath
                    == "snapshots/\(outcome.backupID)/20261223T004931Z.json")

                // Objects landed.
                let store = ObjectStore(destination: world.destination)
                #expect(try store.allObjects().count == 2)

                // The manifest is readable and carries the empty project-info folder.
                let manifestURL = DestinationLayout.storeFolder(in: world.destination)
                    .appendingPathComponent(outcome.manifestPath)
                let manifest = try SnapshotManifestFile.decode(try Data(contentsOf: manifestURL))
                #expect(manifest.entries.contains { $0.path == "Ableton Project Info" && $0.kind == .directory })
                #expect(manifest.fileEntries.count == 2)

                // And the row.
                let rows = try await database.snapshots.snapshots(backupID: outcome.backupID)
                #expect(rows.count == 1)
                #expect(rows[0].verifiedAt != nil)
                #expect(rows[0].contentDigest == manifest.contentDigest())
            }
        }
    }

    /// DESIGN.md §5: "Skip a project if its file list matches the last snapshot."
    @Test func asecondRunOverAnUnchangedProjectWritesNothing() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                let subject = engine(database)

                let first = try await run(subject, world, at: Date(timeIntervalSince1970: 1_797_986_971))
                let second = try await run(subject, world, at: Date(timeIntervalSince1970: 1_797_990_000))

                #expect(first.wroteSomething)
                #expect(!second.wroteSomething)
                #expect(second.bytesAdded == 0)
                if case .unchanged(let matching) = second.result {
                    #expect(matching != 0)
                } else {
                    Issue.record("expected .unchanged, got \(second.result)")
                }
                #expect(try await database.snapshots.snapshots(backupID: first.backupID).count == 1)
            }
        }
    }

    @Test func changingOneFileAddsExactlyOneObject() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                try write(world, "Samples/Recorded/take.wav", "audio bytes")
                let subject = engine(database)
                let first = try await run(subject, world, at: Date(timeIntervalSince1970: 1_797_986_971))

                try write(world, "Samples/Recorded/take.wav", "different audio bytes")
                let second = try await run(subject, world, at: Date(timeIntervalSince1970: 1_797_990_000))

                #expect(second.wroteSomething)
                let store = ObjectStore(destination: world.destination)
                // The unchanged .als is still one object; the changed wav added a second.
                #expect(try store.allObjects().count == 3)
                #expect(try await database.snapshots.snapshots(backupID: first.backupID).count == 2)
            }
        }
    }

    @Test func twoProjectsSharingAFileStoreItOnce() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                let other = world.root.appendingPathComponent("Projects/Other", isDirectory: true)
                try FileManager().createDirectory(
                    at: other.appendingPathComponent("Ableton Project Info"),
                    withIntermediateDirectories: true)
                try Data("identical".utf8).write(to: other.appendingPathComponent("Other.als"))
                try write(world, "Night Bus Home.als", "identical")
                let subject = engine(database)
                let destination = try await destinationRecord(subject, world)
                let stamp = Date(timeIntervalSince1970: 1_797_986_971)

                _ = try await run(subject, world, at: stamp)
                let clock = TestClock(stamp)
                _ = try await subject.snapshot(
                    projectFolder: other, displayName: "Other", to: destination,
                    now: stamp.addingTimeInterval(60),
                    sleep: { clock.advance($0) }, clock: { clock.now })

                #expect(try ObjectStore(destination: world.destination).allObjects().count == 1)
            }
        }
    }

    // MARK: - Identity

    /// The whole reason `project_backup_identity` exists (GitHub #23).
    @Test func aRenamedProjectKeepsItsBackupIdentityWhenShelfIsToldAboutTheMove() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                let subject = engine(database)
                let first = try await run(subject, world, at: Date(timeIntervalSince1970: 1_797_986_971))

                let moved = world.root.appendingPathComponent("Projects/Renamed", isDirectory: true)
                try FileManager().moveItem(at: world.project, to: moved)
                try await database.snapshots.moveIdentity(
                    backupID: first.backupID, toFolderPath: moved.path)

                let identity = try await database.snapshots.identity(folderPath: moved.path)
                #expect(identity?.backupID == first.backupID)
                #expect(try await database.snapshots.snapshots(backupID: first.backupID).count == 1)
            }
        }
    }

    @Test func theProjectMarkerIsWrittenAndIsNotMistakenForAManifest() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                let outcome = try await run(engine(database), world, at: Date(timeIntervalSince1970: 1_797_986_971))

                let folder = DestinationLayout.snapshotsFolder(in: world.destination)
                    .appendingPathComponent(outcome.backupID, isDirectory: true)
                let names = try FileManager().contentsOfDirectory(atPath: folder.path).sorted()
                #expect(names.contains("project.json"))
                #expect(!SnapshotManifestFile.isManifestFileName("project.json"))
            }
        }
    }

    // MARK: - Refusals

    @Test func aDestinationInsideTheProjectIsRefused() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                let inside = world.project.appendingPathComponent("Backups", isDirectory: true)
                try FileManager().createDirectory(at: inside, withIntermediateDirectories: true)
                let record = try await database.destinations.add(
                    kind: .external, name: "Bad", path: inside.path)

                await #expect(throws: SnapshotEngineError.self) {
                    _ = try await engine(database).snapshot(
                        projectFolder: world.project,
                        displayName: "Night Bus Home",
                        to: record,
                        now: Date(timeIntervalSince1970: 1_797_986_971),
                        sleep: { _ in }, clock: { Date(timeIntervalSince1970: 1_797_986_971) })
                }
            }
        }
    }

    @Test func anUnreachableDestinationIsReportedRatherThanCreated() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                let absent = world.root.appendingPathComponent("NotMounted", isDirectory: true)
                let record = try await database.destinations.add(
                    kind: .network, name: "NAS", path: absent.path)

                await #expect(throws: SnapshotEngineError.destinationUnreachable(path: absent.path)) {
                    _ = try await engine(database).snapshot(
                        projectFolder: world.project,
                        displayName: "Night Bus Home",
                        to: record,
                        now: Date(timeIntervalSince1970: 1_797_986_971),
                        sleep: { _ in }, clock: { Date(timeIntervalSince1970: 1_797_986_971) })
                }
                // Principle 3: an unreachable destination is not conjured into existence.
                #expect(!FileManager().fileExists(atPath: absent.path))
            }
        }
    }

    /// DESIGN.md §5: never snapshot a set mid-save.
    @Test func aSetThatKeepsChangingStopsTheRun() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                let subject = engine(database)
                let destination = try await destinationRecord(subject, world)
                let clock = TestClock(Date(timeIntervalSince1970: 1_797_986_971))

                // A file that grows every time it is looked at never settles.
                let growing = NSLock()
                nonisolated(unsafe) var size: Int64 = 0
                let observe: FileSettlePolicy.Observer = { _ in
                    growing.lock(); defer { growing.unlock() }
                    size += 1
                    return FileObservation(size: size, modified: clock.now)
                }

                await #expect(throws: SnapshotEngineError.self) {
                    _ = try await subject.snapshot(
                        projectFolder: world.project,
                        displayName: "Night Bus Home",
                        to: destination,
                        now: Date(timeIntervalSince1970: 1_797_986_971),
                        observe: observe,
                        sleep: { clock.advance($0) },
                        clock: { clock.now })
                }
                #expect(try ObjectStore(destination: world.destination).allObjects().isEmpty)
            }
        }
    }

    // MARK: - The project is never touched (principle 1)

    @Test func aSnapshotLeavesTheProjectTreeByteForByteIdentical() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                try write(world, "Samples/Recorded/take.wav", "audio bytes")
                try write(world, "Bounces/mix v3.wav", "a bounce")
                let before = try TreeFingerprint.read(world.project)

                _ = try await run(engine(database), world, at: Date(timeIntervalSince1970: 1_797_986_971))

                let after = try TreeFingerprint.read(world.project)
                let differences = after.differences(from: before)
                #expect(differences.isEmpty, "the snapshot changed the project:\n\(differences.joined(separator: "\n"))")
            }
        }
    }

    @Test func everythingShelfWritesIsUnderOneFolderOnTheDestination() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                _ = try await run(engine(database), world, at: Date(timeIntervalSince1970: 1_797_986_971))

                let top = try FileManager().contentsOfDirectory(atPath: world.destination.path)
                #expect(top == [DestinationLayout.storeFolderName])
            }
        }
    }

    // MARK: - The hash cache

    @Test func theSecondRunServesHashesFromTheCacheRatherThanRehashing() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                try write(world, "Night Bus Home.als", "<Ableton/>")
                try write(world, "Samples/Recorded/take.wav", "audio bytes")
                let subject = engine(database)

                _ = try await run(subject, world, at: Date(timeIntervalSince1970: 1_797_986_971))
                #expect(try await database.snapshots.hashCacheCount() == 2)

                // Clearing the cache must not change the answer, only the work.
                try await database.snapshots.clearHashCache()
                let second = try await run(subject, world, at: Date(timeIntervalSince1970: 1_797_990_000))
                #expect(!second.wroteSomething)
                #expect(try await database.snapshots.hashCacheCount() == 2)
            }
        }
    }
}
