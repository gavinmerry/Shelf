import Dispatch
import Foundation
import ShelfCore
import Testing

@testable import ShelfPlatform

/// Records what the prober asked the world for. A class because the closures it stands in for are
/// `@Sendable` and cannot mutate a captured `var`.
private final class ProbeSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var mountTableCalls: [[URLResourceKey]?] = []
    private var folders: [URL] = []

    var volumeCalls: [[URLResourceKey]?] {
        lock.lock()
        defer { lock.unlock() }
        return mountTableCalls
    }

    var inspectedFolders: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return folders
    }

    func recordMountTable(_ keys: [URLResourceKey]?) {
        lock.lock()
        mountTableCalls.append(keys)
        lock.unlock()
    }

    func recordInspection(of folder: URL) {
        lock.lock()
        folders.append(folder)
        lock.unlock()
    }
}

@Suite("Probing a destination folder")
struct DestinationProberTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    private func record(path: String) -> DestinationRecord {
        DestinationRecord(id: 1, kind: .external, name: "Scratch", path: path, addedAt: now)
    }

    private func makeFolder() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-destination-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func rootVolumeOnly(_ spy: ProbeSpy) -> DestinationProber.VolumeSource {
        { keys in
            spy.recordMountTable(keys)
            return [URL(fileURLWithPath: "/", isDirectory: true)]
        }
    }

    // MARK: - The mount-table pass

    /// The acceptance case from GitHub #19: a destination on a drive that is not plugged in is
    /// settled from the mount table, without a single call that could block on it.
    @Test func anAbsentVolumeIsSettledWithoutTouchingTheFolder() async {
        let spy = ProbeSpy()
        let prober = DestinationProber(
            volumes: rootVolumeOnly(spy),
            inspect: { folder, _ in
                spy.recordInspection(of: folder)
                return DestinationFolderFacts()
            })

        let probe = await prober.probe(path: "/Volumes/Not Plugged In/Shelf", now: now)

        #expect(!probe.volumeIsMounted)
        #expect(!probe.timedOut)
        #expect(probe.volumePath == nil)
        #expect(probe.availableCapacityBytes == nil)
        #expect(probe.probedAt == now)
        #expect(spy.inspectedFolders.isEmpty, "nothing may stat a path on an absent volume")
        #expect(DestinationStatusRules.classify(
            record: record(path: "/Volumes/Not Plugged In/Shelf"), probe: probe) == .disconnected)
    }

    /// The whole reason the volume source is injectable. `mountedVolumeURLs` evaluates the resource
    /// keys for *every* mounted volume, so asking for capacity here would query the dead share this
    /// pass exists to detect without touching.
    @Test func theMountTablePassAsksForNoResourceKeys() async throws {
        let spy = ProbeSpy()
        let prober = DestinationProber(
            volumes: rootVolumeOnly(spy),
            inspect: { _, _ in DestinationFolderFacts() })

        _ = await prober.probe(path: "/Volumes/Not Plugged In/Shelf", now: now)

        #expect(spy.volumeCalls.count == 1)
        let keys = try #require(spy.volumeCalls.first)
        #expect(keys?.isEmpty ?? true, "prefetching here would ask every mounted volume")
    }

    // MARK: - A mount that does not answer

    /// `stat` on a dead network mount blocks for the better part of a minute and the cards refresh
    /// from the UI, so the caller has to be able to walk away.
    @Test func aFolderThatNeverAnswersGivesUpAtTheTimeout() async {
        // Parks the stand-in inspector instead of sleeping for a fixed time, so the thread it holds
        // is released the moment this test ends.
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let prober = DestinationProber(
            timeout: 0.1,
            volumes: { _ in [URL(fileURLWithPath: "/", isDirectory: true)] },
            inspect: { _, _ in
                _ = release.wait(timeout: .now() + 30)
                return DestinationFolderFacts(folderExists: true, isDirectory: true, isWritable: true)
            })

        let probe = await prober.probe(path: "/Users/x/never-answers", now: now)

        // `timedOut` is the assertion, not the wall clock. The probe gives up via a GCD timer, and
        // measuring real elapsed time here would be measuring how loaded the machine is: swift
        // testing runs suites in parallel, and on a small CI runner this took 72 seconds of
        // wall clock while behaving correctly throughout.
        #expect(probe.timedOut)
        #expect(probe.volumeIsMounted, "the mount table answered even though the folder did not")
        #expect(probe.volumePath == "/")
        #expect(probe.availableCapacityBytes == nil)
        #expect(DestinationStatusRules.classify(
            record: record(path: "/Users/x/never-answers"), probe: probe) == .disconnected)
    }

    /// A probe that does answer must not be made to wait for the deadline.
    ///
    /// `!probe.timedOut` **is** that proof: had it waited out the 30-second deadline the probe
    /// would have come back `.unresponsive` with no facts in it. Asserting elapsed wall-clock time
    /// on top of that only measures the machine.
    @Test func aFolderThatAnswersReturnsStraightAway() async {
        let prober = DestinationProber(
            timeout: 30,
            volumes: { _ in [URL(fileURLWithPath: "/", isDirectory: true)] },
            inspect: { _, _ in
                DestinationFolderFacts(
                    folderExists: true,
                    isDirectory: true,
                    isWritable: true,
                    volumeName: "Macintosh HD",
                    totalCapacityBytes: 100,
                    availableCapacityBytes: 60)
            })

        let probe = await prober.probe(path: "/Users/x/Backups", now: now)

        #expect(!probe.timedOut)
        #expect(probe.volumeName == "Macintosh HD")
        #expect(probe.totalCapacityBytes == 100)
        #expect(probe.availableCapacityBytes == 60)
    }

    // MARK: - The real file system

    /// The real prober, with a timeout generous enough to survive a loaded machine.
    ///
    /// The shipping default is 3 seconds, which is right on a Mac: long enough for a sleeping
    /// drive to spin up, short enough that a card does not sit there looking stuck. It is not
    /// right *here*. Swift Testing runs suites in parallel and the probe's work is dispatched to
    /// a GCD queue, so on a contended CI runner the work item can wait longer than the timeout
    /// before it is ever scheduled — which CI demonstrated, failing this test while the prober
    /// behaved correctly. These tests are about what the probe reports, not how quickly.
    private func realProber() -> DestinationProber {
        DestinationProber(timeout: 60)
    }

    @Test func aRealFolderOnARealVolumeIsConnected() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        let probe = await realProber().probe(path: folder.path, now: now)

        #expect(probe.folderExists)
        #expect(probe.isDirectory)
        #expect(probe.isWritable)
        #expect(probe.volumeIsMounted)
        #expect(!probe.timedOut)
        #expect(probe.volumePath != nil)
        #expect(probe.volumeName != nil)
        #expect((probe.totalCapacityBytes ?? 0) > 0)
        #expect((probe.availableCapacityBytes ?? 0) > 0)
        #expect(DestinationStatusRules.classify(record: record(path: folder.path), probe: probe)
            == .connected)
    }

    @Test func aFolderThatIsNotThereOnAMountedVolumeIsMissing() async {
        let absent = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-absent-\(UUID().uuidString)", isDirectory: true)

        let probe = await realProber().probe(path: absent.path, now: now)

        #expect(probe.volumeIsMounted)
        #expect(!probe.folderExists)
        #expect(!probe.isWritable)
        #expect(DestinationStatusRules.classify(record: record(path: absent.path), probe: probe)
            == .missing)
    }

    /// The acceptance case from GitHub #19, answered by `access(2)` rather than by a trial write
    /// inside the user's folder (principle 1).
    @Test func aReadOnlyFolderIsNotWritable() async throws {
        try #require(NSUserName() != "root", "file modes mean nothing to root")
        let folder = try makeFolder()
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)

        let probe = await realProber().probe(path: folder.path, now: now)

        #expect(probe.folderExists)
        #expect(probe.isDirectory)
        #expect(!probe.isWritable)
        #expect(DestinationStatusRules.classify(record: record(path: folder.path), probe: probe)
            == .readOnly)
    }

    /// DESIGN.md principle 1. A probe reads; it does not leave a marker behind to find out whether
    /// it could have written one.
    @Test func probingWritesNothingIntoTheFolder() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("kept".utf8).write(to: folder.appendingPathComponent("existing.txt"))
        let before = try snapshotOfFolder(folder)

        _ = await realProber().probe(path: folder.path, now: now)

        #expect(try snapshotOfFolder(folder) == before)
    }

    /// Every entry's name, size and modification date, dotfiles included — the cheap local cousin
    /// of `TreeFingerprint`, which lives in the other test target.
    private func snapshotOfFolder(_ folder: URL) throws -> [String: String] {
        let fileManager = FileManager()
        var entries: [String: String] = [:]
        for name in try fileManager.contentsOfDirectory(atPath: folder.path) {
            let attributes = try fileManager.attributesOfItem(
                atPath: folder.appendingPathComponent(name).path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            entries[name] = "\(size)/\(modified)"
        }
        return entries
    }
}
