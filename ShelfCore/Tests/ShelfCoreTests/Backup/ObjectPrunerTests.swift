import Foundation
import Testing

@testable import ShelfCore

/// Every test here builds a real store with real manifests, because the thing being tested is a
/// delete loop and the only interesting question is which files are still there afterwards.
///
/// The timeline is always the same shape: two snapshots on 23 December 2026 with `now` late that
/// evening, so `.standard` retention keeps the evening one and drops the morning one
/// (`supersededLaterThatDay`). Which snapshots survive is `SnapshotRetentionTests`' subject; this
/// suite only cares about what that does to the objects.
@Suite("Pruning unreferenced objects")
struct ObjectPrunerTests {
    private struct World {
        var root: URL
        var destination: URL

        var store: ObjectStore { ObjectStore(destination: destination) }
        var storeFolder: URL { DestinationLayout.storeFolder(in: destination) }
        var snapshotsFolder: URL { DestinationLayout.snapshotsFolder(in: destination) }
    }

    private func withWorld<T>(_ body: (World) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-prune-\(UUID().uuidString)", isDirectory: true)
        let destination = root.appendingPathComponent("T7", isDirectory: true)
        try FileManager().createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager().removeItem(at: root) }
        return try body(World(root: root, destination: destination))
    }

    /// Fixed offsets rather than zone names, so a tzdata update cannot change what these mean.
    private func instant(_ text: String) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return try #require(formatter.date(from: text), "unparsable test instant \(text)")
    }

    /// Puts bytes in the store the way a snapshot run would, and hands back their digest.
    private func object(_ world: World, _ contents: String) throws -> String {
        let source = world.root
            .appendingPathComponent("sources", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: false)
        try FileManager().createDirectory(
            at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: source)
        let sha256 = FileHash.sha256Hex(Data(contents.utf8))
        try world.store.put(contentsOf: source, expecting: sha256)
        return sha256
    }

    @discardableResult
    private func manifest(
        _ world: World,
        backupID: String,
        at date: Date,
        referencing objects: [String]
    ) throws -> String {
        let entries = objects.enumerated().map { index, sha256 in
            SnapshotManifest.Entry(
                path: "Samples/take-\(index).wav",
                kind: .file,
                sha256: sha256,
                size: 1,
                mtime: date.timeIntervalSince1970)
        }
        let manifest = SnapshotManifest(
            backupID: backupID,
            projectPath: "/Users/producer/Music/\(backupID)",
            displayName: backupID,
            createdAt: date,
            entries: entries)
        let relativePath = SnapshotManifestFile.relativePath(
            backupID: backupID, stamp: SnapshotManifestFile.stamp(for: date))
        try write(world, relativePath, try SnapshotManifestFile.encode(manifest))
        return relativePath
    }

    private func write(_ world: World, _ relativePath: String, _ data: Data) throws {
        let url = world.storeFolder.appendingPathComponent(relativePath)
        try FileManager().createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func exists(_ world: World, _ relativePath: String) -> Bool {
        FileManager().fileExists(
            atPath: world.storeFolder.appendingPathComponent(relativePath).path)
    }

    private func pruner(
        _ world: World,
        policy: SnapshotRetentionPolicy = .standard,
        alsoReferenced: Set<String> = [],
        lock: DestinationLock? = nil
    ) -> ObjectPruner {
        ObjectPruner(
            destination: world.destination,
            options: ObjectPruner.Options(policy: policy, alsoReferenced: alsoReferenced),
            lock: lock)
    }

    private func thrownError(_ body: () throws -> Void) -> (any Error)? {
        do {
            try body()
            return nil
        } catch {
            return error
        }
    }

    // MARK: - The reference set

    @Test func anObjectOnlyARetainedSnapshotReferencesSurvives() throws {
        try withWorld { world in
            let evening = try object(world, "evening take")
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"),
                referencing: [evening])

            let report = try pruner(world).prune(now: try instant("2026-12-23 23:00"))

            #expect(report.objectsDeleted == 0)
            #expect(try world.store.contains(evening))
        }
    }

    @Test func anObjectOnlyADroppedSnapshotReferencesGoes() throws {
        try withWorld { world in
            let morningOnly = try object(world, "a take replaced before lunch")
            let evening = try object(world, "evening take")
            let dropped = try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 09:00"),
                referencing: [morningOnly])
            let kept = try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"),
                referencing: [evening])

            let report = try pruner(world).prune(now: try instant("2026-12-23 23:00"))

            #expect(!(try world.store.contains(morningOnly)))
            #expect(try world.store.contains(evening))
            #expect(report.objectsDeleted == 1)
            #expect(report.bytesReclaimed > 0)
            #expect(report.manifestsDeleted == [dropped])
            #expect(!exists(world, dropped))
            #expect(exists(world, kept))
            #expect(report.plan.droppedSnapshots.map(\.reason) == [.supersededLaterThatDay])
            #expect(report.failures.isEmpty)
        }
    }

    /// The case that is easy to get wrong: dedup means most objects in a store are referenced by
    /// several snapshots, so "delete what the dropped snapshot pointed at" deletes live data.
    @Test func anObjectSharedWithADroppedSnapshotSurvives() throws {
        try withWorld { world in
            let shared = try object(world, "a bassline that did not change all day")
            let morningOnly = try object(world, "a take replaced before lunch")
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 09:00"),
                referencing: [shared, morningOnly])
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"),
                referencing: [shared])

            let report = try pruner(world).prune(now: try instant("2026-12-23 23:00"))

            #expect(try world.store.contains(shared))
            #expect(!(try world.store.contains(morningOnly)))
            #expect(report.plan.referencedObjects == [shared])
        }
    }

    /// The same trap across projects: two sets using one sample are one object.
    @Test func anObjectAnotherProjectStillReferencesSurvives() throws {
        try withWorld { world in
            let shared = try object(world, "the same vinyl crackle in both projects")
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 09:00"),
                referencing: [shared])
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"),
                referencing: [])
            try manifest(
                world, backupID: "triple-point", at: try instant("2026-12-23 18:00"),
                referencing: [shared])

            _ = try pruner(world).prune(now: try instant("2026-12-23 23:00"))

            #expect(try world.store.contains(shared))
        }
    }

    /// An interrupted run writes objects and then dies before the manifest. Nothing will ever
    /// reference those, and collecting them is the other half of the job.
    @Test func anOrphanFromAnInterruptedRunIsCollectedEvenWithRetentionOff() throws {
        try withWorld { world in
            let orphan = try object(world, "written just before the drive was unplugged")
            let morning = try object(world, "morning take")
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 09:00"),
                referencing: [morning])
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"),
                referencing: [morning])

            let report = try pruner(world, policy: .keepEverything)
                .prune(now: try instant("2026-12-23 23:00"))

            #expect(report.plan.droppedSnapshots.isEmpty)
            #expect(report.plan.snapshotsKept == 2)
            #expect(!(try world.store.contains(orphan)))
            #expect(try world.store.contains(morning))
        }
    }

    /// Phase 3's archives share the object store. Until they have an index of their own, the
    /// caller passes their references in, rather than finding them swept.
    @Test func objectsPassedInAsAlsoReferencedAreKept() throws {
        try withWorld { world in
            let archived = try object(world, "only an archive points at this")
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"), referencing: [])

            let report = try pruner(world, alsoReferenced: [archived])
                .prune(now: try instant("2026-12-23 23:00"))

            #expect(report.objectsDeleted == 0)
            #expect(try world.store.contains(archived))
        }
    }

    // MARK: - What else lives under snapshots/

    @Test func aProjectMarkerAndATemporaryFileDoNotAbortAPrune() throws {
        try withWorld { world in
            let morningOnly = try object(world, "a take replaced before lunch")
            let evening = try object(world, "evening take")
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 09:00"),
                referencing: [morningOnly])
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"),
                referencing: [evening])
            // The marker the engine writes, an interrupted manifest write, and Finder.
            try write(world, "snapshots/night-bus/project.json", Data(#"{"backupID":"night-bus"}"#.utf8))
            try write(world, "snapshots/night-bus/.4F2C.tmp", Data("half a manifest".utf8))
            try write(world, "snapshots/night-bus/.DS_Store", Data([0x00]))

            let report = try pruner(world).prune(now: try instant("2026-12-23 23:00"))

            #expect(report.plan.manifestsRead == 2)
            #expect(report.plan.ignoredNames.sorted()
                == ["night-bus/.DS_Store", "night-bus/.4F2C.tmp", "night-bus/project.json"].sorted())
            #expect(try world.store.contains(evening))
            #expect(!(try world.store.contains(morningOnly)))
            // Walked past, not deleted: tidying them up is not this job.
            #expect(exists(world, "snapshots/night-bus/project.json"))
            #expect(exists(world, "snapshots/night-bus/.4F2C.tmp"))
        }
    }

    /// The one that matters most. A manifest read as "references nothing" turns every object it
    /// alone points at into something sweepable, so a file named like a manifest that will not
    /// parse has to stop the prune before a single delete.
    @Test func aCorruptManifestAbortsThePruneAndDeletesNothing() throws {
        try withWorld { world in
            let morningOnly = try object(world, "a take replaced before lunch")
            let evening = try object(world, "evening take")
            let orphan = try object(world, "referenced by nothing at all")
            let dropped = try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 09:00"),
                referencing: [morningOnly])
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"),
                referencing: [evening])
            try write(world, "snapshots/night-bus/20261222T090000Z.json", Data("not json".utf8))

            let error = thrownError {
                _ = try pruner(world).prune(now: try instant("2026-12-23 23:00"))
            }

            guard let pruneError = error as? ObjectPruneError,
                  case .manifestUnreadable(let path, _) = pruneError
            else {
                Issue.record("expected manifestUnreadable, got \(String(describing: error))")
                return
            }
            #expect(path.hasSuffix("20261222T090000Z.json"))
            #expect(try world.store.allObjects() == [morningOnly, evening, orphan])
            #expect(exists(world, dropped))
            // And the lock was given back, so the next run is not wedged by this one.
            #expect(try DestinationLock(destination: world.destination).holder() == nil)
        }
    }

    /// A manifest from a newer Shelf may reference objects in a way this build cannot see, so it
    /// is refused rather than read as far as it goes.
    @Test func aManifestFromANewerShelfAbortsThePrune() throws {
        try withWorld { world in
            let only = try object(world, "evening take")
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"),
                referencing: [only])
            var future = SnapshotManifest(
                backupID: "night-bus",
                projectPath: "/Users/producer/Music/night-bus",
                displayName: "night-bus",
                createdAt: try instant("2026-12-23 19:00"),
                entries: [])
            future.version = SnapshotManifest.currentVersion + 1
            try write(
                world, "snapshots/night-bus/20261223T190000Z.json",
                try SnapshotManifestFile.encode(future))

            #expect(throws: ObjectPruneError.self) {
                _ = try pruner(world).prune(now: try instant("2026-12-23 23:00"))
            }
            #expect(try world.store.contains(only))
        }
    }

    /// `snapshots/` missing is also what a half-mounted drive or a cloud folder mid-sync looks
    /// like, and "no manifests" is the reading that deletes the whole store.
    @Test func aDestinationWithNoSnapshotsFolderIsANoOpNotAMassDelete() throws {
        try withWorld { world in
            let everything = try object(world, "every object on the drive")

            let report = try pruner(world).prune(now: try instant("2026-12-23 23:00"))

            #expect(report.objectsDeleted == 0)
            #expect(report.plan.unreferencedObjects.isEmpty)
            #expect(try world.store.contains(everything))
        }
    }

    @Test func anUnreachableDestinationIsReportedNotTreatedAsEmpty() throws {
        try withWorld { world in
            let pruner = ObjectPruner(
                destination: world.root.appendingPathComponent("not-mounted", isDirectory: true))
            let now = try instant("2026-12-23 23:00")

            #expect(throws: (any Error).self) { _ = try pruner.prune(now: now) }
        }
    }

    // MARK: - The lock

    /// Two prunes at once would both read the manifests, both decide an object is unreferenced,
    /// and both delete it — or worse, one would sweep what the other had just written.
    @Test func aSecondPruneCannotRunWhileOneIsInFlight() throws {
        try withWorld { world in
            let morningOnly = try object(world, "a take replaced before lunch")
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 09:00"),
                referencing: [morningOnly])
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"), referencing: [])

            // Stand in for the run already under way: a live process, elsewhere in Shelf.
            let other = DestinationLock(
                destination: world.destination,
                owner: DestinationLock.Owner(
                    processID: 4242,
                    host: DestinationLock.Owner.current().host,
                    processName: "Shelf"))
            _ = try other.acquire(purpose: .snapshot, now: try instant("2026-12-23 22:00"))

            #expect(throws: DestinationLockError.self) {
                _ = try pruner(world).prune(now: try instant("2026-12-23 23:00"))
            }
            // Declined, not half done.
            #expect(try world.store.contains(morningOnly))
            #expect(exists(world, "snapshots/night-bus/20261223T090000Z.json"))
        }
    }

    /// The same lock, left behind by a run that crashed. With a probe that can say the owner is
    /// gone, the destination is not stuck for ever.
    @Test func aStaleLockIsBrokenAndThePruneProceeds() throws {
        try withWorld { world in
            let morningOnly = try object(world, "a take replaced before lunch")
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 09:00"),
                referencing: [morningOnly])
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"), referencing: [])

            let crashed = DestinationLock(
                destination: world.destination,
                owner: DestinationLock.Owner(
                    processID: 4242,
                    host: DestinationLock.Owner.current().host,
                    processName: "Shelf"))
            _ = try crashed.acquire(purpose: .snapshot, now: try instant("2026-12-22 22:00"))

            let report = try pruner(
                world,
                lock: DestinationLock(destination: world.destination, isRunning: { _ in false }))
                .prune(now: try instant("2026-12-23 23:00"))

            #expect(report.objectsDeleted == 1)
            #expect(!(try world.store.contains(morningOnly)))
        }
    }

    @Test func previewReportsWhatAPruneWouldDoWithoutDoingIt() throws {
        try withWorld { world in
            let morningOnly = try object(world, "a take replaced before lunch")
            let evening = try object(world, "evening take")
            let dropped = try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 09:00"),
                referencing: [morningOnly])
            try manifest(
                world, backupID: "night-bus", at: try instant("2026-12-23 18:00"),
                referencing: [evening])

            let plan = try pruner(world).preview(now: try instant("2026-12-23 23:00"))

            #expect(plan.unreferencedObjects == [morningOnly])
            #expect(plan.droppedSnapshots.map(\.relativePath) == [dropped])
            #expect(try world.store.allObjects() == [morningOnly, evening])
            #expect(exists(world, dropped))
            #expect(try DestinationLock(destination: world.destination).holder() == nil)
        }
    }
}
