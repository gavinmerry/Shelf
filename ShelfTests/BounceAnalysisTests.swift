import AVFoundation
import Foundation
import Testing
@testable import Shelf

/// Covers the pieces behind the waveform: the analyzer, the service that bounds its
/// concurrency, and the store the player bar reads.
@Suite("Bounce analysis")
struct BounceAnalysisDiagnosticTests {
    private func makeTone(_ directory: URL, name: String, seconds: Double = 2) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(44_100 * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            let data = buffer.floatChannelData![channel]
            for frame in 0..<Int(frames) {
                data[frame] = Float(sin(2 * .pi * 220 * Double(frame) / 44_100)) * 0.2
            }
        }
        try file.write(from: buffer)
        return url
    }

    @Test("BounceAnalyzer finishes on a plain generated file", .timeLimit(.minutes(1)))
    func analyzerFinishes() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("analyzer-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try makeTone(dir, name: "tone.caf")

        let analysis = try BounceAnalyzer.analyze(url, peakBuckets: 2_000)
        #expect(analysis.properties.duration > 1.9)
        #expect(analysis.peaks.minimums.isEmpty == false)
    }

    @Test("BounceAnalysisService returns, rather than hanging on its permit", .timeLimit(.minutes(1)))
    func serviceReturns() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("service-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try makeTone(dir, name: "tone.caf")

        let analysis = try await BounceAnalysisService().analyze(url)
        #expect(analysis.properties.duration > 1.9)
    }

    @Test("The service survives being hammered harder than its concurrency limit", .timeLimit(.minutes(1)))
    func serviceHandlesMoreThanItsLimit() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("burst-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let urls = try (0..<12).map { try makeTone(dir, name: "tone\($0).caf", seconds: 0.5) }

        let service = BounceAnalysisService(maxConcurrent: 2)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for url in urls {
                group.addTask { _ = try await service.analyze(url) }
            }
            try await group.waitForAll()
        }
    }
}

@Suite("Analysis store wiring")
@MainActor
struct BounceAnalysisStoreTests {
    private func tone(_ directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("tone.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        for channel in 0..<2 {
            let data = buffer.floatChannelData![channel]
            for frame in 0..<44_100 {
                data[frame] = Float(sin(2 * .pi * 220 * Double(frame) / 44_100)) * 0.2
            }
        }
        try file.write(from: buffer)
        return url
    }

    /// Regression: this returned `.analysing`, so any bounce with no recorded analysis showed
    /// a spinner that nothing could resolve — and hid that analysis had never been started.
    @Test("A URL the store has never seen is idle, not stuck measuring", .timeLimit(.minutes(1)))
    func unknownURLIsIdle() throws {
        let store = BounceAnalysisStore(runsAnalysis: false)
        let unknown = URL(fileURLWithPath: "/tmp/never-analysed.wav")
        #expect(store.state(for: unknown) == .idle)
    }

    @Test("analyse reaches .ready", .timeLimit(.minutes(1)))
    func analyseReachesReady() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try tone(dir)

        let store = BounceAnalysisStore()
        store.analyse(url)

        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if case .ready = store.state(for: url) { return }
            if case let .failed(message) = store.state(for: url) {
                Issue.record("Analysis failed: \(message)")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("Still not ready after 30s — state is \(store.state(for: url))")
    }
}
