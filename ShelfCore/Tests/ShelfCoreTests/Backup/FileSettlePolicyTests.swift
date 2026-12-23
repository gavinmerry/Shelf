import Foundation
import Testing
@testable import ShelfCore

@Suite("Waiting for a set to stop being written")
struct FileSettlePolicyTests {
    /// A fixed point to measure from. Nothing here reads the system clock.
    private let start = Date(timeIntervalSince1970: 1_797_986_971)

    /// One look at a file. `mtime` is seconds after `start`: the time of the write that produced
    /// this state, which is not the time the look was taken.
    private func look(_ size: Int64, mtime: TimeInterval = 0) -> FileObservation {
        FileObservation(size: size, modified: start.addingTimeInterval(mtime))
    }

    private func policy(
        quietPeriod: TimeInterval = 3,
        timeout: TimeInterval = 60,
        pollInterval: TimeInterval = 1
    ) -> FileSettlePolicy {
        FileSettlePolicy(quietPeriod: quietPeriod, timeout: timeout, pollInterval: pollInterval)
    }

    // MARK: - A file that is not being written

    @Test func aFileThatNeverChangesSettlesOnceTheQuietPeriodHasPassed() {
        let still = look(4096)
        let verdict = policy().verdict(
            replaying: Array(repeating: still, count: 6), startingAt: start)

        #expect(verdict == .settled(still))
    }

    /// The quiet period runs from when Shelf started watching, not from the first look: Shelf
    /// cannot tell whether a write finished a minute or a millisecond before it arrived.
    @Test func theSameFileIsNotSettledBeforeTheQuietPeriodIsUp() {
        let verdict = policy().verdict(
            replaying: Array(repeating: look(4096), count: 3), startingAt: start)

        #expect(verdict == .keepWaiting(quietFor: 2))
    }

    @Test func oneLookIsNeverEnough() {
        #expect(policy().verdict(replaying: [look(4096)], startingAt: start)
            == .keepWaiting(quietFor: 0))
    }

    // MARK: - A file Live is saving

    /// The test the whole design exists for, and it runs in microseconds rather than really
    /// waiting out a timeout.
    @Test func aFileThatChangesOnEveryLookNeverSettlesAndEventuallyGivesUp() {
        let script = (0..<40).map { look(Int64(1000 + $0 * 37), mtime: Double($0)) }

        let verdict = policy(timeout: 10).verdict(replaying: script, startingAt: start)

        #expect(verdict == .neverSettled(waitedFor: 10))
    }

    /// A growing `.als` that stops growing: settled a quiet period after the *last* change, not
    /// after the first look.
    @Test func aFileThatChangesThenStopsSettlesAQuietPeriodAfterTheLastChange() {
        let script = [
            look(1000, mtime: 0),
            look(2000, mtime: 1),
            look(3000, mtime: 2),
            look(3000, mtime: 2),
            look(3000, mtime: 2),
            look(3000, mtime: 2),
            look(3000, mtime: 2),
        ]
        var tracker = policy().tracker(startedAt: start)
        var verdicts: [FileSettleVerdict] = []
        for (tick, state) in script.enumerated() {
            verdicts.append(tracker.observe(state, at: start.addingTimeInterval(Double(tick))))
        }

        #expect(verdicts[2] == .keepWaiting(quietFor: 0))
        #expect(verdicts[3] == .keepWaiting(quietFor: 1))
        #expect(verdicts[4] == .keepWaiting(quietFor: 2))
        // Three seconds after the change at tick 2, not three seconds after the watch began.
        #expect(verdicts[5] == .settled(look(3000, mtime: 2)))
        #expect(tracker.lastChangeAt == start.addingTimeInterval(2))
    }

    /// Live touches a set again while Shelf is already waiting. The clock restarts; it does not
    /// carry on from the earlier quiet stretch.
    @Test func aChangeHalfwayThroughRestartsTheQuietPeriod() {
        let script = [
            look(1000, mtime: 0),
            look(1000, mtime: 0),
            look(2000, mtime: 2),
            look(2000, mtime: 2),
            look(2000, mtime: 2),
            look(2000, mtime: 2),
        ]
        var tracker = policy().tracker(startedAt: start)
        var verdicts: [FileSettleVerdict] = []
        for (tick, state) in script.enumerated() {
            verdicts.append(tracker.observe(state, at: start.addingTimeInterval(Double(tick))))
        }

        #expect(!verdicts[3].isSettled)
        #expect(!verdicts[4].isSettled)
        #expect(verdicts[5] == .settled(look(2000, mtime: 2)))
    }

    /// Why both facts are compared. Live rewrites an `.als` in place, so a save that replaces the
    /// contents with the same number of bytes moves only the mtime — and a size-only policy would
    /// hand the snapshot engine a file it is still writing.
    @Test func aStableSizeWithAMovingModificationTimeIsNotSettled() {
        let script = (0..<40).map { look(4096, mtime: Double($0)) }

        let verdict = policy(timeout: 10).verdict(replaying: script, startingAt: start)

        #expect(verdict == .neverSettled(waitedFor: 10))
    }

    /// The mirror image: the mtime holds still while the file grows. Some writers only update mtime
    /// when the file is closed.
    @Test func aStableModificationTimeWithAGrowingSizeIsNotSettled() {
        let script = (0..<40).map { look(Int64(1000 + $0 * 64), mtime: 0) }

        let verdict = policy(timeout: 10).verdict(replaying: script, startingAt: start)

        #expect(verdict == .neverSettled(waitedFor: 10))
    }

    /// Settling wins a tie with the deadline: a file that goes quiet exactly as time runs out is
    /// safe to copy, and failing the backup there would be pointless.
    @Test func aFileThatGoesQuietExactlyAsTimeRunsOutIsSettled() {
        let script = [
            look(1000, mtime: 0),
            look(2000, mtime: 1),
            look(2000, mtime: 1),
            look(2000, mtime: 1),
            look(2000, mtime: 1),
        ]

        let verdict = policy(timeout: 4).verdict(replaying: script, startingAt: start)

        #expect(verdict == .settled(look(2000, mtime: 1)))
    }

    // MARK: - A file that goes away

    /// Live renames a set, the user moves the project, or the volume unmounts. None of that gets
    /// better by looking again, so it is reported rather than waited out.
    @Test func aFileThatVanishesMidWaitIsReportedRatherThanWaitedOn() {
        let script: [FileObservation?] = [look(1000), look(1000), nil, look(1000)]

        let verdict = policy().verdict(replaying: script, startingAt: start)

        #expect(verdict == .vanished)
    }

    @Test func aFileThatWasNeverThereIsVanishedToo() {
        #expect(policy().verdict(replaying: [nil], startingAt: start) == .vanished)
    }

    // MARK: - Degenerate settings

    @Test func aQuietPeriodOfZeroSettlesOnTheFirstLook() {
        #expect(policy(quietPeriod: 0).verdict(replaying: [look(1)], startingAt: start)
            == .settled(look(1)))
    }

    @Test func negativeSettingsAreClampedRatherThanTrusted() {
        let clamped = FileSettlePolicy(quietPeriod: -5, timeout: -5, pollInterval: -5)
        #expect(clamped.quietPeriod == 0)
        #expect(clamped.timeout == 0)
        #expect(clamped.pollInterval > 0)
    }

    @Test func anEmptyScriptIsNotAVerdictAboutAnything() {
        #expect(policy().verdict(replaying: [], startingAt: start) == .keepWaiting(quietFor: 0))
    }

    // MARK: - The real wait, with a scripted file and a scripted clock

    @Test func theWaitReturnsAsSoonAsTheFileSettles() async throws {
        let file = ScriptedFile(looks: Array(repeating: look(4096), count: 10))
        let clock = ScriptedClock(now: start)
        let subject = policy()

        let verdict = try await subject.waitForSettle(
            URL(fileURLWithPath: "/tmp/Night Bus Home/Night Bus Home.als"),
            observe: { _ in file.next() },
            sleep: { seconds in clock.advance(seconds) },
            now: { clock.now() })

        #expect(verdict == .settled(look(4096)))
        // Four looks a second apart: the one that started the watch and three more.
        #expect(file.reads == 4)
    }

    @Test func theWaitGivesUpOnAFileThatIsStillBeingWritten() async throws {
        let file = ScriptedFile(looks: (0..<100).map { look(Int64(1000 + $0), mtime: Double($0)) })
        let clock = ScriptedClock(now: start)
        let subject = policy(timeout: 10)

        let verdict = try await subject.waitForSettle(
            URL(fileURLWithPath: "/tmp/Night Bus Home/Night Bus Home.als"),
            observe: { _ in file.next() },
            sleep: { seconds in clock.advance(seconds) },
            now: { clock.now() })

        #expect(verdict == .neverSettled(waitedFor: 10))
    }

    /// A backup the user stopped must not sit here for the rest of the timeout.
    @Test func aCancelledWaitThrowsRatherThanRunningOutTheTimeout() async {
        let file = ScriptedFile(looks: (0..<10_000).map { look(Int64(1000 + $0), mtime: Double($0)) })
        let subject = policy(timeout: 3600)

        let task = Task {
            try await subject.waitForSettle(
                URL(fileURLWithPath: "/tmp/Night Bus Home/Night Bus Home.als"),
                observe: { _ in file.next() },
                sleep: { _ in await Task.yield() },
                now: { Date() })
        }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
    }

    // MARK: - The real reader

    /// Guards the reason `statFile` uses `FileManager.attributesOfItem`: `NSURL` caches resource
    /// values, so a poller built on `URL.resourceValues` can be handed the first look for ever —
    /// which would report every file as settled while it was still being written.
    @Test func theRealReaderSeesAFileChangeUnderIt() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-settle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let url = root.appendingPathComponent("Night Bus Home.als")
        try Data(repeating: 0x41, count: 1024).write(to: url)
        let first = FileSettlePolicy.statFile(url)
        try Data(repeating: 0x41, count: 4096).write(to: url)
        let second = FileSettlePolicy.statFile(url)

        #expect(first?.size == 1024)
        #expect(second?.size == 4096)
        #expect(first != second)
    }

    @Test func theRealReaderReportsAMissingFileAsNothingRatherThanThrowing() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-absent-\(UUID().uuidString).als")
        #expect(FileSettlePolicy.statFile(url) == nil)
    }
}

// MARK: - Doubles

/// A file whose every look is written down in advance. Locked rather than an actor because
/// `FileSettlePolicy.Observer` is a synchronous closure.
private final class ScriptedFile: @unchecked Sendable {
    private let lock = NSLock()
    private var looks: [FileObservation?]
    private var index = 0

    init(looks: [FileObservation?]) {
        self.looks = looks
    }

    /// The next scripted look, or the last one for ever once the script runs out.
    func next() -> FileObservation? {
        lock.lock()
        defer { lock.unlock() }
        let look = looks.isEmpty ? nil : looks[min(index, looks.count - 1)]
        index += 1
        return look
    }

    var reads: Int {
        lock.lock()
        defer { lock.unlock() }
        return index
    }
}

/// Time that only moves when the wait sleeps, so a test covering a one-minute timeout finishes
/// instantly.
private final class ScriptedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(now: Date) {
        self.current = now
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        current = current.addingTimeInterval(seconds)
    }
}
