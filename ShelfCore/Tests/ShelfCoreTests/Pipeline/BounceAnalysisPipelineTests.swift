import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

/// The indexer's audio pass (DESIGN.md 4.9).
///
/// The bar these are written against: a 219-second mp3 took 20 seconds to measure in a Debug
/// build, so the user must pay that once, on import, and never again when they press play. The
/// second-run test therefore asserts that the analyser was *called zero times*, not that the run
/// was quick — a fast run proves nothing about where the numbers came from.
@Suite("Bounce analysis in the indexer")
struct BounceAnalysisPipelineTests {

    // MARK: - Helpers

    private static func indexer(
        _ library: IndexerTestLibrary,
        _ database: ShelfDatabase,
        analyser: (any BounceAnalysing)?,
        configure: (inout LibraryIndexer.Options) -> Void = { _ in }
    ) -> LibraryIndexer {
        var options = LibraryIndexer.Options()
        options.userLibraryRoot = library.userLibrary
        options.packRoots = []
        options.bounceAnalyser = analyser
        options.peakBuckets = 32
        configure(&options)
        return LibraryIndexer(
            database: database,
            options: options,
            fileExistence: RootScopedExistenceChecker([library.root]))
    }

    private static func bouncesByName(_ database: ShelfDatabase) async throws -> [String: BounceRecord] {
        var byName: [String: BounceRecord] = [:]
        for project in try await database.library.projects() {
            guard let id = project.id else { continue }
            for bounce in try await database.library.bounces(projectID: id) {
                byName[(bounce.path as NSString).lastPathComponent] = bounce
            }
        }
        return byName
    }

    /// Three bounces across two projects, plus an empty file, which is the kind of thing a real
    /// library contains and the only way the `-infinity` loudness path gets exercised.
    private static func seedBounces(_ library: IndexerTestLibrary) throws {
        try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
        try library.addFixtureProject(named: "Dusty Garage", keepingBackups: false)
        try library.addBounce(toProjectNamed: "Night Bus Home", named: "mix v1.wav", seconds: 3)
        try library.addBounce(toProjectNamed: "Night Bus Home", named: "mix v2.wav", seconds: 5)
        try library.addBounce(toProjectNamed: "Dusty Garage", named: "rough.wav", seconds: 7)
        try library.addBounce(toProjectNamed: "Dusty Garage", named: "silence.wav", seconds: 0)
    }

    // MARK: - A cold import

    @Test("A cold run measures every bounce and stores the numbers and the envelope")
    func analysesEveryBounceOnce() async throws {
        try await withIndexerTestLibrary { library, database in
            try Self.seedBounces(library)
            let analyser = RecordingBounceAnalyser()

            let summary = try await Self.indexer(library, database, analyser: analyser)
                .refresh(roots: [library.root])

            #expect(summary.bouncesAnalysed == 4)
            #expect(summary.bouncesFailed == 0)
            #expect(summary.bouncesSkipped == 0)
            #expect(summary.failures.isEmpty)
            #expect(analyser.names == ["mix v1.wav", "mix v2.wav", "rough.wav", "silence.wav"])

            let bounces = try await Self.bouncesByName(database)
            #expect(bounces.count == 4)
            let mix = try #require(bounces["mix v2.wav"])
            #expect(mix.duration == 5)
            #expect(mix.sampleRate == 44_100)
            #expect(mix.lufsI == -15)
            #expect(mix.lufsStMax == -10)
            #expect(mix.truePeak == -1)
            #expect(mix.lra == 6)
            #expect(mix.correlation == 0.75)
            let hash = try #require(mix.hash)
            let expectedHash = try FileHash.sha256Hex(
                contentsOf: library.project("Night Bus Home")
                    .appendingPathComponent("mix v2.wav"))
            #expect(hash == expectedHash)
            #expect(hash.count == 64)

            // The envelope on disk has to be this file's, not merely some file's.
            let peaksPath = try #require(mix.peaksPath)
            let peaks = try WaveformPeaksFile.read(URL(fileURLWithPath: peaksPath))
            #expect(peaks.channelCount == 2)
            #expect(peaks.bucketCount == 32)
            #expect(peaks.maximums[0][0] == 0.5)
            #expect(peaks.minimums[0][0] == -0.5)

            // Nothing passed the gate in an empty file, so those columns are NULL rather than a
            // number no UI could format.
            let silence = try #require(bounces["silence.wav"])
            #expect(silence.duration == 0)
            #expect(silence.lufsI == nil)
            #expect(silence.truePeak == nil)
            #expect(silence.peaksPath != nil)
        }
    }

    @Test("Peaks are written beside the database, never into the project folder")
    func peaksStayOutOfProjectFolders() async throws {
        try await withIndexerTestLibrary { library, database in
            try Self.seedBounces(library)
            try await Self.indexer(library, database, analyser: RecordingBounceAnalyser())
                .refresh(roots: [library.root])

            let expected = library.root.appendingPathComponent("peaks", isDirectory: true)
            let written = try FileManager()
                .contentsOfDirectory(atPath: expected.path)
                .filter { $0.hasSuffix(".peaks") }
            #expect(written.count == 4, "expected four envelopes in \(expected.path)")

            for bounce in try await Self.bouncesByName(database).values {
                let path = try #require(bounce.peaksPath)
                #expect(path.hasPrefix(expected.path + "/"), "peaks landed at \(path)")
            }
            for name in ["Night Bus Home", "Dusty Garage"] {
                let stray = try FileManager()
                    .contentsOfDirectory(atPath: library.project(name).path)
                    .filter { $0.hasSuffix(".peaks") }
                #expect(stray.isEmpty, "Shelf wrote \(stray) into \(name)")
            }
        }
    }

    @Test("No analyser means bounces are catalogued but never measured")
    func withoutAnAnalyserNothingIsMeasured() async throws {
        try await withIndexerTestLibrary { library, database in
            try Self.seedBounces(library)

            let summary = try await Self.indexer(library, database, analyser: nil)
                .refresh(roots: [library.root])

            #expect(summary.bouncesAnalysed == 0)
            #expect(summary.bouncesSkipped == 0)
            let bounces = try await Self.bouncesByName(database)
            #expect(bounces.count == 4)
            #expect(bounces.values.allSatisfy { $0.hash == nil && $0.peaksPath == nil })
            #expect(!FileManager().fileExists(
                atPath: library.root.appendingPathComponent("peaks").path))
        }
    }

    // MARK: - The second run, which is the whole point

    @Test("A second run measures nothing at all")
    func aSecondRunAnalysesNothing() async throws {
        try await withIndexerTestLibrary { library, database in
            try Self.seedBounces(library)
            try await Self.indexer(library, database, analyser: RecordingBounceAnalyser())
                .refresh(roots: [library.root])
            let before = try await Self.bouncesByName(database)

            let second = RecordingBounceAnalyser()
            let summary = try await Self.indexer(library, database, analyser: second)
                .refresh(roots: [library.root])

            #expect(second.count == 0, "it measured \(second.names) again")
            #expect(summary.bouncesAnalysed == 0)
            #expect(summary.bouncesSkipped == 4)
            #expect(summary.bouncesFailed == 0)

            let after = try await Self.bouncesByName(database)
            #expect(after.mapValues(\.hash) == before.mapValues(\.hash))
            #expect(after.mapValues(\.duration) == before.mapValues(\.duration))
            #expect(after.mapValues(\.peaksPath) == before.mapValues(\.peaksPath))
            #expect(after.values.allSatisfy { $0.hash != nil })
        }
    }

    @Test("Only the bounce that changed is measured again")
    func aChangedBounceIsReanalysed() async throws {
        try await withIndexerTestLibrary { library, database in
            try Self.seedBounces(library)
            try await Self.indexer(library, database, analyser: RecordingBounceAnalyser())
                .refresh(roots: [library.root])
            let before = try await Self.bouncesByName(database)

            // Re-exported at a different length: a new size, a new modification time.
            try library.addBounce(toProjectNamed: "Night Bus Home", named: "mix v2.wav", seconds: 9)

            let second = RecordingBounceAnalyser()
            let summary = try await Self.indexer(library, database, analyser: second)
                .refresh(roots: [library.root])

            #expect(second.names == ["mix v2.wav"])
            #expect(summary.bouncesAnalysed == 1)
            #expect(summary.bouncesSkipped == 3)

            let after = try await Self.bouncesByName(database)
            #expect(after["mix v2.wav"]?.duration == 9)
            #expect(after["mix v2.wav"]?.hash != before["mix v2.wav"]?.hash)
            #expect(after["mix v1.wav"]?.hash == before["mix v1.wav"]?.hash)
            #expect(after["rough.wav"]?.hash == before["rough.wav"]?.hash)
        }
    }

    // MARK: - Things that go wrong

    @Test("One unreadable bounce is reported and the rest are still measured")
    func oneFailureDoesNotStopTheRun() async throws {
        try await withIndexerTestLibrary { library, database in
            try Self.seedBounces(library)
            let analyser = RecordingBounceAnalyser(failingNames: ["rough.wav"])

            let summary = try await Self.indexer(library, database, analyser: analyser)
                .refresh(roots: [library.root])

            #expect(summary.bouncesAnalysed == 3)
            #expect(summary.bouncesFailed == 1)
            #expect(summary.failures.count == 1)
            let failure = try #require(summary.failures.first)
            #expect(failure.path.hasSuffix("rough.wav"))
            #expect(failure.reason.contains("could not be decoded"))

            let bounces = try await Self.bouncesByName(database)
            #expect(bounces["rough.wav"]?.hash == nil)
            #expect(bounces["mix v1.wav"]?.hash != nil)
            #expect(bounces["mix v2.wav"]?.hash != nil)
            #expect(bounces["silence.wav"]?.hash != nil)

            // And the next run tries the broken one again rather than writing it off.
            let retry = RecordingBounceAnalyser()
            let second = try await Self.indexer(library, database, analyser: retry)
                .refresh(roots: [library.root])
            #expect(retry.names == ["rough.wav"])
            #expect(second.bouncesAnalysed == 1)
        }
    }

    // MARK: - Progress

    @Test("Progress reaches the analysing phase with a real count behind it")
    func progressReportsTheAudioPass() async throws {
        try await withIndexerTestLibrary { library, database in
            try Self.seedBounces(library)
            let recorder = ProgressRecorder()

            try await Self.indexer(library, database, analyser: RecordingBounceAnalyser())
                .refresh(roots: [library.root], progress: recorder.callback)

            #expect(recorder.phases() == [.scanning, .parsing, .saving, .analysingBounces, .finished])

            let analysing = recorder.reports.filter { $0.phase == .analysingBounces }
            #expect(analysing.count == 5, "one report up front and one per bounce")
            #expect(analysing.allSatisfy { $0.bouncesTotal == 4 })
            #expect(analysing.map(\.bouncesAnalysed) == [0, 1, 2, 3, 4])
            #expect(analysing.first?.fractionComplete == 0.6)
            #expect(analysing.last?.fractionComplete == 1)

            // The bar may never go backwards, whichever phase it is in.
            let fractions = recorder.reports.compactMap(\.fractionComplete)
            #expect(zip(fractions, fractions.dropFirst()).allSatisfy { $0 <= $1 })

            let last = try #require(recorder.reports.last)
            #expect(last.phase == .finished)
            #expect(last.bouncesAnalysed == 4)
            #expect(last.bouncesTotal == 4)
            #expect(last.fractionComplete == 1)
        }
    }

    @Test("The set phases leave room for the audio pass, and take it all back when there is none")
    func theBarIsSharedWithTheAudioPass() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            try library.addBounce(toProjectNamed: "Night Bus Home", named: "mix v1.wav", seconds: 3)

            let withAudio = ProgressRecorder()
            try await Self.indexer(library, database, analyser: RecordingBounceAnalyser())
                .refresh(roots: [library.root], progress: withAudio.callback)
            let parsing = try #require(withAudio.reports.last { $0.phase == .parsing })
            #expect(parsing.setsParsed == parsing.setsTotal)
            #expect(parsing.fractionComplete == 0.6)

            // A second database, so the sets are parsed again rather than read from the cache.
            let plain = try ShelfDatabase(
                fileURL: library.root.appendingPathComponent("plain.db", isDirectory: false))
            let withoutAudio = ProgressRecorder()
            try await Self.indexer(library, plain, analyser: nil)
                .refresh(roots: [library.root], progress: withoutAudio.callback)
            // Nothing to measure, so the set phases own the whole bar.
            let plainParsing = try #require(withoutAudio.reports.last { $0.phase == .parsing })
            #expect(plainParsing.setsParsed == plainParsing.setsTotal)
            #expect(plainParsing.fractionComplete == 1)
        }
    }

    // MARK: - Cancellation

    @Test("Cancelling during the audio pass stops it part-way")
    func cancellingStopsTheAudioPass() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            for index in 0..<12 {
                try library.addBounce(
                    toProjectNamed: "Night Bus Home",
                    named: "mix \(index).wav",
                    seconds: Double(index + 1))
            }

            let box = CancellationBox()
            let analyser = RecordingBounceAnalyser(onAnalyse: { _ in box.cancel() })
            let indexer = Self.indexer(library, database, analyser: analyser) {
                $0.maxConcurrentAnalyses = 1
            }
            let root = library.root

            let task = Task { try await indexer.refresh(roots: [root]) }
            box.adopt(task)

            await #expect(throws: CancellationError.self) {
                _ = try await task.value
            }
            #expect(analyser.count < 12, "it measured all \(analyser.count) despite cancellation")
            let measured = try await Self.bouncesByName(database).values.filter { $0.hash != nil }
            #expect(measured.count < 12, "\(measured.count) of 12 rows were still written")
        }
    }
}

// MARK: - A stand-in analyser

/// `LocalizedError` like the app's `AudioDecodeError`, so the reason the indexer records is the
/// message a real decode failure would produce rather than "error 0".
enum FakeAnalysisError: Error, LocalizedError {
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "\(name) could not be decoded"
        }
    }
}

/// Stands in for the app's AVFoundation analyser, and records what it was asked to measure.
///
/// The numbers are derived from the file's length so a test can tell one bounce's analysis from
/// another's: `bytes / 1000` seconds, and an envelope whose peak is a tenth of that.
final class RecordingBounceAnalyser: BounceAnalysing, @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [URL] = []
    private let failingNames: Set<String>
    private let onAnalyse: (@Sendable (URL) -> Void)?

    init(
        failingNames: Set<String> = [],
        onAnalyse: (@Sendable (URL) -> Void)? = nil
    ) {
        self.failingNames = failingNames
        self.onAnalyse = onAnalyse
    }

    var urls: [URL] {
        lock.withLock { seen }
    }

    /// Sorted, because the indexer measures several bounces at once.
    var names: [String] {
        urls.map(\.lastPathComponent).sorted()
    }

    var count: Int { urls.count }

    func analyse(_ url: URL, peakBuckets: Int) async throws -> AnalysedBounce {
        lock.withLock { seen.append(url) }
        onAnalyse?(url)
        try Task.checkCancellation()

        let name = url.lastPathComponent
        if failingNames.contains(name) { throw FakeAnalysisError.unreadable(name) }

        let bytes = (try? Data(contentsOf: url).count) ?? 0
        let seconds = Double(bytes) / 1_000
        let sampleRate = 44_100.0
        let peak = Float(seconds / 10)
        let lows = [Float](repeating: -peak, count: peakBuckets)
        let highs = [Float](repeating: peak, count: peakBuckets)

        return AnalysedBounce(
            duration: seconds,
            sampleRate: sampleRate,
            loudness: LoudnessResult(
                integratedLUFS: seconds > 0 ? -10 - seconds : -.infinity,
                shortTermMaxLUFS: seconds > 0 ? -5 - seconds : -.infinity,
                momentaryMaxLUFS: seconds > 0 ? -4 - seconds : -.infinity,
                loudnessRange: seconds > 0 ? 6 : -.infinity,
                truePeakDBTP: seconds > 0 ? -1 : -.infinity,
                samplePeakDBFS: seconds > 0 ? -1 : -.infinity,
                correlation: seconds > 0 ? 0.75 : 0,
                frameCount: Int(seconds * sampleRate),
                durationSeconds: seconds),
            peaks: WaveformPeaks(
                channelCount: 2,
                framesPerBucket: 64,
                minimums: [lows, lows],
                maximums: [highs, highs]))
    }
}
