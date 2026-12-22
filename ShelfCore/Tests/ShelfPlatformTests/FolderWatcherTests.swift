import Foundation
import Testing

@testable import ShelfPlatform

/// Collects batches until `predicate` is satisfied, or gives up. The timeout exists
/// so a broken watcher fails the test instead of hanging CI.
private func waitForBatch(
    _ stream: AsyncStream<FolderChangeBatch>,
    timeout: Duration = .seconds(20),
    where predicate: @escaping @Sendable (FolderChangeBatch) -> Bool
) async -> FolderChangeBatch? {
    await withTaskGroup(of: FolderChangeBatch?.self) { group in
        group.addTask {
            for await batch in stream where predicate(batch) {
                return batch
            }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

/// Runs a shell command and waits for it.
///
/// `kFSEventStreamCreateFlagIgnoreSelf` filters out writes made by the watching
/// process, so a test that writes its own files sees nothing at all. Live is a
/// separate process, and so is this.
@discardableResult
private func shell(_ script: String) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", script]
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

private struct TempWatchFolder {
    let url: URL
    /// FSEvents reports fully resolved paths, so the test compares against this.
    let canonicalPath: String

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shelf-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        canonicalPath = CanonicalPath.resolve(url)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    /// Shell-safe absolute path of a file inside the folder.
    func quoted(_ relativePath: String) -> String {
        "'" + url.appendingPathComponent(relativePath).path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

@Suite("FSEvents folder watching", .serialized)
struct FolderWatcherTests {
    @Test("Watch roots are canonicalised, because FSEvents reports resolved paths")
    func canonicalisesRoots() {
        let canonical = FolderWatcher.canonicalise([
            URL(fileURLWithPath: "/tmp", isDirectory: true),
            URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        ])
        #expect(canonical == ["/private/tmp"], "/tmp and /private/tmp are the same root")
    }

    @Test("resolvingSymlinksInPath alone is not enough, which is why realpath is used")
    func resolvingSymlinksIsNotEnough() {
        let tmp = URL(fileURLWithPath: "/tmp", isDirectory: true)
        #expect(tmp.resolvingSymlinksInPath().path == "/tmp", "Foundation strips /private back off")
        #expect(CanonicalPath.resolve(tmp) == "/private/tmp")
    }

    @Test("A trailing slash does not create a second root")
    func canonicalisationDeduplicates() {
        let canonical = FolderWatcher.canonicalise([
            URL(fileURLWithPath: "/private/tmp", isDirectory: true),
            URL(fileURLWithPath: "/private/tmp/", isDirectory: true)
        ])
        #expect(canonical == ["/private/tmp"])
    }

    @Test("A path that does not exist falls back instead of returning nothing")
    func canonicalisesMissingPath() {
        let missing = URL(fileURLWithPath: "/private/tmp/shelf-does-not-exist-\(UUID().uuidString)")
        let resolved = CanonicalPath.resolve(missing)
        #expect(CanonicalPath.resolve(missing.path) == nil, "realpath cannot resolve a missing path")
        #expect(resolved.hasPrefix("/"))
        #expect(resolved.hasSuffix(missing.lastPathComponent))
    }

    @Test("A path is attributed to the root that contains it")
    func rootAttribution() {
        let roots = ["/Users/x/Music/Ableton", "/Volumes/Drive/Sets"]
        #expect(FolderWatcher.root(containing: "/Users/x/Music/Ableton/A/a.als", in: roots)
            == "/Users/x/Music/Ableton")
        #expect(FolderWatcher.root(containing: "/Volumes/Drive/Sets", in: roots)
            == "/Volumes/Drive/Sets")
        #expect(FolderWatcher.root(containing: "/Users/x/Music/AbletonOther/a.als", in: roots) == nil)
        #expect(FolderWatcher.root(containing: "/elsewhere", in: roots) == nil)
    }

    @Test("Starting with no roots is an error, not a silent no-op")
    func noRootsThrows() {
        let watcher = FolderWatcher(roots: [])
        #expect(throws: FolderWatcherError.noRoots) { try watcher.start() }
        #expect(watcher.isRunning == false)
    }

    @Test("Starting twice is rejected")
    func doubleStartThrows() throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.1, coalescingWindow: 0.05)
        try watcher.start()
        defer { watcher.finish() }
        #expect(watcher.isRunning)
        #expect(throws: FolderWatcherError.alreadyRunning) { try watcher.start() }
    }

    @Test("Stop and start again works without leaking the stream")
    func stopThenStart() throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.1, coalescingWindow: 0.05)
        try watcher.start()
        watcher.stop()
        #expect(watcher.isRunning == false)
        try watcher.start()
        #expect(watcher.isRunning)
        watcher.finish()
        #expect(watcher.isRunning == false)
    }

    @Test("Finishing ends the consumer's stream")
    func finishEndsTheStream() async throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.1, coalescingWindow: 0.05)
        try watcher.start()
        watcher.finish()

        var batches = 0
        for await _ in watcher.changes { batches += 1 }
        #expect(batches == 0)
    }

    @Test("Creating a file delivers a batch naming it", .timeLimit(.minutes(1)))
    func reportsCreatedFile() async throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.1, coalescingWindow: 0.1)
        try watcher.start()
        defer { watcher.finish() }

        // Give FSEvents a moment to arm the stream before touching the folder.
        try await Task.sleep(for: .milliseconds(400))

        try shell("printf one > \(folder.quoted("Idea.als"))")

        let expected = folder.canonicalPath + "/Idea.als"
        let batch = await waitForBatch(watcher.changes) { batch in
            batch.changes.contains { $0.path == expected }
        }

        let received = try #require(batch, "no FSEvents batch named \(expected)")
        #expect(received.affectedRoots == [folder.canonicalPath])
        #expect(received.lastEventID > 0)

        let change = try #require(received.changes.first { $0.path == expected })
        #expect(change.isFile)
        #expect(change.root == folder.canonicalPath)
    }

    @Test("An atomic save is reported, temp-path noise and all", .timeLimit(.minutes(1)))
    func reportsAtomicSave() async throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        try Data("original".utf8).write(to: folder.url.appendingPathComponent("Set.als"))

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.1, coalescingWindow: 0.2)
        try watcher.start()
        defer { watcher.finish() }
        try await Task.sleep(for: .milliseconds(400))

        // The same shape Live uses: write a temp sibling, then rename over the target.
        try shell(
            "printf modified > \(folder.quoted("Set.als.sb-6f370ff4-KsWGwU")) && "
                + "mv \(folder.quoted("Set.als.sb-6f370ff4-KsWGwU")) \(folder.quoted("Set.als"))"
        )

        let expected = folder.canonicalPath + "/Set.als"
        let batch = await waitForBatch(watcher.changes) { batch in
            batch.changes.contains { $0.path == expected }
        }
        let received = try #require(batch, "no FSEvents batch named \(expected)")

        // Some reported paths may already be gone; nothing here may be opened.
        let vanished = received.changes.filter { !FileManager.default.fileExists(atPath: $0.path) }
        #expect(vanished.allSatisfy { $0.path.hasPrefix(folder.canonicalPath) })
        #expect(received.affectedRoots == [folder.canonicalPath])
    }

    @Test("A burst of writes coalesces into few batches", .timeLimit(.minutes(1)))
    func coalescesBursts() async throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.3, coalescingWindow: 0.5)
        try watcher.start()
        defer { watcher.finish() }
        try await Task.sleep(for: .milliseconds(400))

        try shell((0..<10).map { "printf x > \(folder.quoted("file-\($0).txt"))" }.joined(separator: "; "))

        let expected = folder.canonicalPath + "/file-9.txt"
        let batch = await waitForBatch(watcher.changes) { batch in
            batch.changes.contains { $0.path == expected }
        }
        let received = try #require(batch, "no batch mentioned the last file of the burst")
        // Ten writes inside one latency+coalescing window arrive together, not one by one.
        #expect(received.changes.count > 1)
    }

    @Test("Subdirectories created after the stream started are watched", .timeLimit(.minutes(1)))
    func watchesNewSubdirectories() async throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.1, coalescingWindow: 0.1)
        try watcher.start()
        defer { watcher.finish() }
        try await Task.sleep(for: .milliseconds(400))

        try shell("mkdir -p \(folder.quoted("New Project"))")
        try await Task.sleep(for: .milliseconds(300))
        try shell("printf set > \(folder.quoted("New Project/Deep.als"))")

        let expected = folder.canonicalPath + "/New Project/Deep.als"
        let batch = await waitForBatch(watcher.changes) { batch in
            batch.changes.contains { $0.path == expected }
        }
        #expect(batch != nil, "recursive watching should reach \(expected)")
    }

    @Test("Resuming needs a matching volume UUID")
    func resumptionRules() throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.1, coalescingWindow: 0.05)
        let roots = watcher.canonicalRoots
        #expect(roots == [folder.canonicalPath])

        let token = watcher.resumeToken()
        #expect(token.eventID > 0)
        #expect(token.volumeUUIDs[folder.canonicalPath] != nil, "the temp volume should have a UUID")

        #expect(FolderWatcherState.resumption(for: nil, canonicalRoots: roots) == .fullRescanRequired)
        #expect(FolderWatcherState.resumption(for: token, canonicalRoots: roots) == .replayingHistory)

        let wrongVolume = FolderWatchResumeToken(
            eventID: token.eventID,
            volumeUUIDs: [folder.canonicalPath: "00000000-0000-0000-0000-000000000000"]
        )
        #expect(FolderWatcherState.resumption(for: wrongVolume, canonicalRoots: roots) == .fullRescanRequired)

        let missingVolume = FolderWatchResumeToken(eventID: token.eventID, volumeUUIDs: [:])
        #expect(FolderWatcherState.resumption(for: missingVolume, canonicalRoots: roots) == .fullRescanRequired)

        let zeroID = FolderWatchResumeToken(eventID: 0, volumeUUIDs: token.volumeUUIDs)
        #expect(FolderWatcherState.resumption(for: zeroID, canonicalRoots: roots) == .fullRescanRequired)
    }

    @Test("Starting without a token reports that a full rescan is needed")
    func startWithoutTokenRequiresRescan() throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.1, coalescingWindow: 0.05)
        defer { watcher.finish() }
        #expect(try watcher.start() == .fullRescanRequired)
    }

    @Test("History recorded before the stream existed is replayed", .timeLimit(.minutes(1)))
    func replaysHistory() async throws {
        let folder = try TempWatchFolder()
        defer { folder.remove() }

        let probe = FolderWatcher(roots: [folder.url])
        let token = probe.resumeToken()

        // Written while nothing was watching.
        try shell("printf a > \(folder.quoted("replayed.als"))")
        try await Task.sleep(for: .milliseconds(300))

        let watcher = FolderWatcher(roots: [folder.url], latency: 0.1, coalescingWindow: 0.1)
        #expect(try watcher.start(resuming: token) == .replayingHistory)
        defer { watcher.finish() }

        let expected = folder.canonicalPath + "/replayed.als"
        let batch = await waitForBatch(watcher.changes) { batch in
            batch.changes.contains { $0.path == expected }
        }
        #expect(batch != nil, "history replay should have delivered \(expected)")
    }

    @Test("Two roots are watched by the one stream", .timeLimit(.minutes(1)))
    func watchesSeveralRoots() async throws {
        let first = try TempWatchFolder()
        let second = try TempWatchFolder()
        defer {
            first.remove()
            second.remove()
        }

        let watcher = FolderWatcher(roots: [first.url, second.url], latency: 0.1, coalescingWindow: 0.1)
        try watcher.start()
        defer { watcher.finish() }
        try await Task.sleep(for: .milliseconds(400))

        try shell("printf a > \(second.quoted("Second.als"))")

        let expected = second.canonicalPath + "/Second.als"
        let batch = await waitForBatch(watcher.changes) { batch in
            batch.changes.contains { $0.path == expected }
        }
        let received = try #require(batch, "the second root should be watched too")
        #expect(received.affectedRoots == [second.canonicalPath])
    }
}
