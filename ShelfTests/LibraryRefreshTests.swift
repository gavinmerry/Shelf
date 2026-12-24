import AVFoundation
import Foundation
import ShelfCore
import ShelfPlatform
import Testing
@testable import Shelf

// MARK: - Support

/// Records what the app asked the indexer to do, and can hold work open so a test can look at
/// the window while a refresh is in flight.
actor RecordingIndexer: LibraryIndexing {
    enum Hold: Sendable {
        case nothing
        case scans
        case projectRefreshes
    }

    private(set) var refreshCount = 0
    private(set) var refreshedRoots: [[String]] = []
    private(set) var refreshedProjects: [String] = []
    private let hold: Hold
    private var released = false

    init(holding hold: Hold = .nothing) {
        self.hold = hold
    }

    /// Lets whatever is being held finish. Call it before a test ends.
    func release() {
        released = true
    }

    @discardableResult
    func refresh(
        roots: [URL],
        options: LibraryIndexOptions,
        progress: @Sendable @escaping (LibraryIndexProgress) -> Void
    ) async throws -> LibraryIndexSummary {
        refreshCount += 1
        refreshedRoots.append(roots.map(\.path))
        if hold == .scans { try await waitForRelease() }
        return LibraryIndexSummary()
    }

    func refreshProject(at folder: URL, options: LibraryIndexOptions) async throws {
        refreshedProjects.append(folder.path)
        if hold == .projectRefreshes { try await waitForRelease() }
    }

    private func waitForRelease() async throws {
        while !released {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// Wraps the real analyser so a test can count how many files were actually decoded.
actor CountingBounceAnalyser: BounceAnalysing {
    private(set) var analysed: [String] = []
    private let inner = LiveBounceAnalyser()

    func analyse(_ url: URL, peakBuckets: Int) async throws -> AnalysedBounce {
        analysed.append(url.lastPathComponent)
        return try await inner.analyse(url, peakBuckets: peakBuckets)
    }
}

enum RefreshTestSupport {
    static let repositoryRoot: URL = {
        var url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
        while url.path != "/" {
            if FileManager.default.fileExists(
                atPath: url.appendingPathComponent("fixtures/README.md").path) {
                return url
            }
            url = url.deletingLastPathComponent()
        }
        fatalError("Could not locate the repository root from \(#filePath)")
    }()

    static var fixtureSet: URL {
        repositoryRoot
            .appendingPathComponent("fixtures/Triple Point - UKG Idea 2", isDirectory: true)
            .appendingPathComponent("Triple Point - UKG Idea 2.als", isDirectory: false)
    }

    static func makeTempRoot(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("shelf-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A project folder Live would recognise: one set, and a bounce exported beside it.
    @discardableResult
    static func makeProject(in root: URL, named name: String, bounce: String?) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: fixtureSet,
            to: folder.appendingPathComponent("\(name).als", isDirectory: false))
        if let bounce {
            try writeTone(to: folder.appendingPathComponent(bounce, isDirectory: false))
        }
        return folder
    }

    /// Longer than one 400 ms gating block, or there is no integrated loudness to store
    /// (DESIGN.md 7, EBU R128).
    static func writeTone(to url: URL, seconds: Double = 2) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(44_100 * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            let samples = buffer.floatChannelData![channel]
            for frame in 0..<Int(frames) {
                samples[frame] = Float(sin(2 * .pi * 220 * Double(frame) / 44_100)) * 0.2
            }
        }
        try file.write(from: buffer)
    }

    static func change(_ path: String, in root: String) -> FolderChangeBatch {
        FolderChangeBatch(
            changes: [FolderChange(
                path: path,
                root: root,
                isDirectory: false,
                isFile: true,
                mustRescanSubtree: false)],
            requiresFullRescan: false,
            historyComplete: true,
            lastEventID: 1)
    }

    /// Polls rather than sleeping a fixed time: the work is on other tasks and CI is slow.
    static func eventually(
        timeout: Duration = .seconds(10),
        _ condition: @Sendable () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }
}

/// An `AppModel` over a throwaway database, with folder watching off so the only refreshes a
/// test sees are the ones it asked for.
@MainActor
struct RefreshEnvironment {
    let root: URL
    let database: ShelfDatabase
    let indexer: RecordingIndexer
    let model: AppModel

    static func make(
        indexer: RecordingIndexer = RecordingIndexer(),
        sweepInterval: Duration = .seconds(3_600),
        lastScanFinishedAt: Date? = nil
    ) async throws -> RefreshEnvironment {
        let root = try RefreshTestSupport.makeTempRoot("refresh")
        let library = root.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let database = try ShelfDatabase(
            fileURL: root.appendingPathComponent("app/library.db", isDirectory: false))
        try await database.settings.setValue(false, for: SettingsKeys.watchLibraryFolders)
        _ = try await database.library.addLibraryFolder(path: library.path)
        if let lastScanFinishedAt {
            try await database.settings.setValue(
                lastScanFinishedAt.timeIntervalSince1970,
                for: AppSettingsKeys.lastScanFinishedAt)
        }

        let model = AppModel(
            database: database,
            indexer: indexer,
            sweepInterval: sweepInterval)
        return RefreshEnvironment(
            root: root, database: database, indexer: indexer, model: model)
    }

    var libraryFolder: URL { root.appendingPathComponent("library", isDirectory: true) }

    func tearDown() {
        model.cancelScan()
        try? FileManager.default.removeItem(at: root)
    }
}

// MARK: - Launch and the periodic backstop

@MainActor
@Suite("Looking for new audio")
struct LibraryRefreshTests {
    /// A library that was indexed yesterday, which is the case that matters: the user exported
    /// a bounce with Shelf closed and will not go looking for a Rescan button.
    @Test("Opening Shelf refreshes a library it has already indexed")
    func launchRefreshesAnAlreadyIndexedLibrary() async throws {
        let env = try await RefreshEnvironment.make(
            lastScanFinishedAt: Date(timeIntervalSinceNow: -86_400))
        defer { env.tearDown() }

        await env.model.reload()
        #expect(env.model.lastScanFinishedAt != nil)
        #expect(await env.indexer.refreshCount == 0)

        await env.model.start()

        #expect(await RefreshTestSupport.eventually { await env.indexer.refreshCount == 1 })
        #expect(await env.indexer.refreshedRoots == [[env.libraryFolder.path]])
    }

    /// What the watcher's callback does with the folders it coalesced.
    @Test("A folder the watcher flags is re-read on its own")
    func aFlaggedFolderIsReRead() async throws {
        let env = try await RefreshEnvironment.make()
        defer { env.tearDown() }
        let project = env.libraryFolder
            .appendingPathComponent("Night Bus Home", isDirectory: true)

        env.model.scheduleRefresh(folders: [project.path])

        #expect(await RefreshTestSupport.eventually {
            await env.indexer.refreshedProjects == [project.path]
        })
        #expect(await env.indexer.refreshCount == 0)
    }

    @Test("The backstop keeps looking while the window stays open")
    func theSweepRunsOnItsOwnTimer() async throws {
        let env = try await RefreshEnvironment.make(sweepInterval: .milliseconds(60))
        defer { env.tearDown() }

        await env.model.start()

        // One for the launch refresh; the rest can only have come from the timer.
        #expect(await RefreshTestSupport.eventually { await env.indexer.refreshCount >= 3 })
    }

    @Test("The backstop is skipped while a scan is already running")
    func theSweepIsSkippedWhileScanning() async throws {
        let env = try await RefreshEnvironment.make(indexer: RecordingIndexer(holding: .scans))
        defer { env.tearDown() }

        await env.model.reload()
        env.model.rescan()
        #expect(env.model.scan.isRunning)
        #expect(await RefreshTestSupport.eventually { await env.indexer.refreshCount == 1 })

        env.model.sweepForNewAudio()
        env.model.sweepForNewAudio()
        try await Task.sleep(for: .milliseconds(200))

        #expect(await env.indexer.refreshCount == 1)
        #expect(env.model.scan.isRunning)
        await env.indexer.release()
    }

    /// Live saving a set keeps per-project refreshes running without ever setting the scan
    /// phase, so the backstop has to look at `isBusy`, not `isRunning`: a full rescan started on
    /// top of those would fight them for the database.
    @Test("The backstop is skipped while projects are still being re-read")
    func theSweepIsSkippedWhileProjectsAreRefreshing() async throws {
        let env = try await RefreshEnvironment.make(
            indexer: RecordingIndexer(holding: .projectRefreshes))
        defer { env.tearDown() }
        await env.model.reload()

        env.model.scheduleRefresh(folders: [env.libraryFolder.path])
        #expect(await RefreshTestSupport.eventually {
            await MainActor.run { env.model.scan.updatingProjectCount > 0 }
        })
        #expect(!env.model.scan.isRunning)

        env.model.sweepForNewAudio()
        try await Task.sleep(for: .milliseconds(200))

        #expect(await env.indexer.refreshCount == 0)
        await env.indexer.release()
    }
}

// MARK: - The watcher

@MainActor
@Suite("Noticing a bounce exported while Shelf is open")
struct LibraryWatcherBurstTests {
    @MainActor
    final class Recorder {
        var projectBatches: [[String]] = []
        var fullRescans = 0
    }

    /// Exporting one bounce emits several FSEvents paths — a temp file, the final name, the
    /// folder — and one of them is already gone by the time anything looks. All of it has to
    /// collapse into a single re-stat of the project.
    @Test("One export causes exactly one refresh")
    @MainActor
    func anExportBurstCausesOneRefresh() async throws {
        let root = try RefreshTestSupport.makeTempRoot("watcher")
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("Night Bus Home", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let canonicalRoot = CanonicalPath.resolve(root)
        let canonicalProject = try #require(CanonicalPath.resolve(project.path))

        let watcher = LibraryWatcher(debounce: .milliseconds(50))
        watcher.setProjectFolders([project.path])
        let recorder = Recorder()
        watcher.callbacks = LibraryWatcher.Callbacks(
            projectsChanged: { recorder.projectBatches.append($0) },
            fullRescanNeeded: { recorder.fullRescans += 1 })

        for path in [
            "\(canonicalProject)/.Night Bus Home 1.wav.sb-3f21a0c4-kqPl8z",
            "\(canonicalProject)/Night Bus Home 1.wav",
            canonicalProject,
        ] {
            watcher.ingest(RefreshTestSupport.change(path, in: canonicalRoot))
        }

        // Waited for rather than slept past (GitHub #76). The flush is a `Task { @MainActor }`
        // that sleeps for the debounce, so under a loaded suite it lands whenever the main actor
        // next frees up — which is not inside any fixed 600ms. That is what made this test, and
        // `matchesThroughTheTmpSymlink`, fail together about one run in four while passing alone.
        // `eventually`'s condition is nonisolated, so the read hops back: the watcher and its
        // callbacks are `@MainActor`, and polling from anywhere else would be reading `recorder`
        // while the main actor writes it.
        #expect(await RefreshTestSupport.eventually {
            await MainActor.run { recorder.projectBatches.count == 1 }
        })

        // *Then* wait, because the claim is "exactly one": the absence of a second refresh can
        // only be established by giving one time to arrive. Many debounces' worth.
        try await Task.sleep(for: .milliseconds(600))

        #expect(recorder.projectBatches == [[canonicalProject]])
        #expect(recorder.fullRescans == 0)
    }

    /// The canonical path is the whole point: Foundation's `resolvingSymlinksInPath()` strips
    /// `/private` back off, so the stored folder would never match an FSEvents path
    /// (DESIGN.md 4.1).
    @Test("A project folder under /tmp still matches its event path")
    @MainActor
    func matchesThroughTheTmpSymlink() async throws {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("shelf-tmp-\(UUID().uuidString)", isDirectory: true)
        let project = root.appendingPathComponent("Glasshouse", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let watcher = LibraryWatcher(debounce: .milliseconds(50))
        watcher.setProjectFolders([project.path])
        let recorder = Recorder()
        watcher.callbacks = LibraryWatcher.Callbacks(
            projectsChanged: { recorder.projectBatches.append($0) },
            fullRescanNeeded: { recorder.fullRescans += 1 })

        let eventPath = "/private\(project.path)/Glasshouse 2.wav"
        #expect(project.resolvingSymlinksInPath().path != "/private\(project.path)")
        watcher.ingest(RefreshTestSupport.change(eventPath, in: "/private/tmp"))

        // Waited for, not slept past — see `anExportBurstCausesOneRefresh` (GitHub #76).
        #expect(
            await RefreshTestSupport.eventually {
                await MainActor.run { recorder.projectBatches == [["/private\(project.path)"]] }
            },
            "The batch should arrive with /private intact; last saw \(recorder.projectBatches)")
        #expect(recorder.fullRescans == 0)
    }
}

// MARK: - Progress

@Suite("Showing the measuring pass")
struct BounceAnalysisProgressTests {
    private func analysing(_ done: Int, of total: Int) -> LibraryIndexProgress {
        var progress = LibraryIndexProgress()
        progress.phase = .analysingBounces
        progress.bouncesAnalysed = done
        progress.bouncesTotal = total
        return progress
    }

    @Test("The status line says what is happening and how far it has got")
    func reportsBouncesMeasured() {
        var state = ScanState()
        state.begin()
        state.apply(analysing(12, of: 54))

        #expect(state.isRunning)
        #expect(state.statusText == "Measuring bounces\(ShelfGlyph.ellipsis) 12 of 54")
        #expect(state.percentText == "22%")
        #expect(state.fractionComplete == 12.0 / 54.0)
    }

    /// The indexer reports no fraction for a phase whose total it does not know up front; the
    /// measuring pass counts its files first, so the bar must never sit at zero.
    @Test("The percentage is derived from the counts when the indexer gives none")
    func derivesTheFractionFromTheCounts() {
        var state = ScanState()
        state.begin()
        state.apply(analysing(54, of: 54))
        #expect(state.fractionComplete == 1)
        #expect(state.percentText == "100%")
    }

    @Test("A finished run stops claiming to be measuring")
    func finishedClearsTheMeasuringPhase() {
        var state = ScanState()
        state.begin()
        state.apply(analysing(3, of: 3))
        #expect(state.isRunning)

        var done = LibraryIndexProgress()
        done.phase = .finished
        done.fractionComplete = 1
        state.apply(done)

        #expect(!state.isRunning)
        #expect(state.statusText.isEmpty)
        #expect(state.percentText == nil)
    }
}

// MARK: - End to end

@Suite("Measuring bounces through the live indexer", .serialized)
struct LiveBounceAnalysisWiringTests {
    private func options() -> LibraryIndexOptions {
        var options = LibraryIndexOptions()
        options.parsesBackups = false
        return options
    }

    @Test("A refresh measures a new bounce, and refreshing again measures nothing",
          .timeLimit(.minutes(2)))
    func measuresOnceAndThenLeavesItAlone() async throws {
        let root = try RefreshTestSupport.makeTempRoot("analysis")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try RefreshTestSupport.makeProject(in: library, named: "Night Bus Home", bounce: "bounce.wav")

        let database = try ShelfDatabase(
            fileURL: root.appendingPathComponent("app/library.db", isDirectory: false))
        let analyser = CountingBounceAnalyser()
        let indexer = LiveLibraryIndexer(database: database, bounceAnalyser: analyser)

        let first = try await indexer.refresh(roots: [library], options: options()) { _ in }

        #expect(await analyser.analysed == ["bounce.wav"])
        #expect(first.bouncesAnalysed == 1)
        #expect(first.bouncesFailed == 0)

        let stored = try #require(await database.library.projectSummaries().first)
        let projectID = try #require(stored.project.id)
        let bounce = try #require(await database.library.bounces(projectID: projectID).first)
        #expect(bounce.hash != nil)
        #expect((bounce.duration ?? 0) > 1.9)
        #expect(bounce.lufsI != nil)
        #expect(bounce.sampleRate == 44_100)
        let peaksPath = try #require(bounce.peaksPath)
        #expect(FileManager.default.fileExists(atPath: peaksPath))
        // Principle 2: nothing Shelf writes may land in a project folder.
        #expect(!peaksPath.hasPrefix(library.path))

        let second = try await indexer.refresh(roots: [library], options: options()) { _ in }
        #expect(await analyser.analysed == ["bounce.wav"])
        #expect(second.bouncesAnalysed == 0)
        #expect(second.bouncesSkipped == 1)
    }

    /// Playback reads the stored peaks instead of decoding the file again, which is the whole
    /// reason for the pass.
    @Test("The stored peaks can be read back", .timeLimit(.minutes(2)))
    func peaksSurviveTheRoundTrip() async throws {
        let root = try RefreshTestSupport.makeTempRoot("peaks")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try RefreshTestSupport.makeProject(in: library, named: "Glasshouse", bounce: "mixdown.wav")

        let database = try ShelfDatabase(
            fileURL: root.appendingPathComponent("app/library.db", isDirectory: false))
        let indexer = LiveLibraryIndexer(
            database: database, bounceAnalyser: CountingBounceAnalyser())
        _ = try await indexer.refresh(roots: [library], options: options()) { _ in }

        let project = try #require(await database.library.projectSummaries().first)
        let projectID = try #require(project.project.id)
        let bounce = try #require(await database.library.bounces(projectID: projectID).first)
        let bounceID = try #require(bounce.id)
        let peaks = try #require(await database.library.peaks(forBounceID: bounceID))

        #expect(peaks.channelCount == 2)
        #expect(peaks.bucketCount > 0)
        #expect(peaks.maximums.first?.contains { $0 > 0.1 } == true)
    }
}
