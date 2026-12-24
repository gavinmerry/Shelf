import Dispatch
import Foundation
import ShelfCore
import ShelfTestSupport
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
    /// it could have written one. Measured with the same `TreeFingerprint` the read-only suite in
    /// `ShelfCoreTests` uses, so the probe is held to the content hash and not just the size.
    @Test func probingWritesNothingIntoTheFolder() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("kept".utf8).write(to: folder.appendingPathComponent("existing.txt"))
        let before = try TreeFingerprint.read(folder)

        _ = await realProber().probe(path: folder.path, now: now)

        #expect(try TreeFingerprint.read(folder).differences(from: before).isEmpty)
    }
    // MARK: - The timeout has to survive a busy Mac (GitHub #62)

    /// The property the timeout exists for: answer on time when the machine is loaded, not only
    /// when it is idle.
    ///
    /// Both the probe's work and its deadline used to go to `DispatchQueue.global(qos: .utility)`.
    /// Saturate that pool and neither runs — the work is not scheduled *and neither is the rescue*
    /// — so the probe reported `timedOut` for a folder that was local, present and writable all
    /// along. CI showed 278 seconds against a 60-second timeout before this was fixed.
    ///
    /// **The flood has to exhaust the pool, and it has to clear.** It did the first and not the
    /// second: 64 items each sleeping two seconds from whenever GCD got round to starting them took
    /// 195 seconds to drain on a CI runner and tripped this test's own one-minute limit on `main`.
    /// The probe was fine throughout — it runs on a dedicated thread — but nothing else in the
    /// process could get a global-queue thread until the flood cleared, including whatever the
    /// `await` below needed to resume on.
    ///
    /// The width stays at 64, because that is GCD's own limit for the global queue and **anything
    /// less does not reproduce the bug**: measured against the pre-fix implementation, 64 items
    /// fails it and four-per-core passes it, so trimming the width would have quietly turned this
    /// into a test of nothing. What changed is that the items now share one wall-clock deadline
    /// instead of each sleeping its own two seconds.
    ///
    /// Against the old implementation the deadline could not fire until the flood cleared and was
    /// overdue by then, so this fails there; against a dedicated thread and an independent timer it
    /// answers immediately — 0.03 seconds locally.
    /// GCD's own ceiling for the global concurrent queue. Enough to exhaust it, and measured to be
    /// the point at which the pre-fix implementation actually fails.
    private static let floodWidth = 64

    @Test("A probe still answers while the utility pool is saturated", .timeLimit(.minutes(1)))
    func aSaturatedUtilityPoolDoesNotFakeATimeout() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }

        // Self-releasing rather than semaphore-gated: against the old implementation the probe
        // never returns, so a `defer`-ed signal would never run and this would deadlock instead
        // of failing.
        //
        // Every item exits at the *same wall-clock instant* rather than sleeping its own two
        // seconds. That is the difference between a blip and a denial of service: GCD adds threads
        // to an over-committed global queue slowly, a few per second, so 64 items that each sleep
        // two seconds from whenever they happen to start take minutes to drain on a small machine
        // — and until they do, nothing else in the process can have a global-queue thread either.
        // With a shared deadline the late starters find it already passed and exit at once, so the
        // flood is over in about 1.5 seconds on any machine.
        let floodEnds = Date().addingTimeInterval(1.5)
        for _ in 0..<Self.floodWidth {
            DispatchQueue.global(qos: .utility).async {
                while Date() < floodEnds { Thread.sleep(forTimeInterval: 0.02) }
            }
        }

        let probe = await DestinationProber(timeout: 1).probe(path: folder.path, now: now)

        #expect(!probe.timedOut, "The probe timed out on a local folder because the pool was busy")
        #expect(probe.folderExists)
        #expect(probe.isWritable)
        #expect(
            DestinationStatusRules.classify(record: record(path: folder.path), probe: probe)
                == .connected,
            "A busy Mac must not make a healthy destination read as disconnected")
    }

}
