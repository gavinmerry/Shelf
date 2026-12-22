import AVFoundation
import Foundation
import Testing
import ShelfCore
@testable import Shelf

/// Pressing play used to measure the file again every time, even though the indexer had already
/// stored the answer. In Release that showed as a flash of the measuring spinner; in Debug it was
/// twenty seconds of it.
@Suite("Stored bounce analysis")
@MainActor
struct StoredBounceAnalysisLoaderTests {
    private func tone(_ directory: URL, seconds: Double = 1) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("bounce.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(44_100 * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            let data = buffer.floatChannelData![channel]
            for frame in 0..<Int(frames) {
                data[frame] = Float(sin(2 * .pi * 220 * Double(frame) / 44_100)) * 0.25
            }
        }
        try file.write(from: buffer)
        return url
    }

    private func database(_ directory: URL) throws -> ShelfDatabase {
        try ShelfDatabase(fileURL: directory.appendingPathComponent("library.db"))
    }

    /// Registers the bounce the way the indexer does, so the loader has a row to find.
    private func seedBounce(_ database: ShelfDatabase, projectFolder: URL, bounce: URL) async throws -> Int64 {
        let values = try bounce.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let id = try await database.library.save(
            ProjectScanInput(
                folderPath: projectFolder.path,
                displayName: "Night Bus Home",
                bounces: [BounceRecord(
                    path: bounce.path,
                    size: Int64(values.fileSize ?? 0),
                    mtime: values.contentModificationDate?.timeIntervalSince1970 ?? 0)]))
        let rows = try await database.library.bounces(projectID: id)
        return try #require(rows.first?.id)
    }

    @Test("A measured bounce is saved and then read back without measuring again", .timeLimit(.minutes(1)))
    func savesThenReads() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("loader-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = try tone(dir.appendingPathComponent("Night Bus Home", isDirectory: true))
        let db = try database(dir)
        _ = try await seedBounce(db, projectFolder: dir.appendingPathComponent("Night Bus Home"), bounce: url)

        let loader = StoredBounceAnalysisLoader(store: db.library)
        #expect(await loader.analysis(for: url) == nil, "nothing is stored yet")

        let measured = try BounceAnalyzer.analyze(url, peakBuckets: 2_000)
        await loader.save(measured)

        let cached = try #require(await loader.analysis(for: url))
        #expect(abs(cached.properties.duration - measured.properties.duration) < 0.05)
        #expect(cached.peaks.bucketCount == measured.peaks.bucketCount)
        #expect(abs(cached.loudness.integratedLUFS - measured.loudness.integratedLUFS) < 0.01)
    }

    @Test("A re-exported bounce is not served from the cache", .timeLimit(.minutes(1)))
    func staleFileIsRejected() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stale-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let projectFolder = dir.appendingPathComponent("Night Bus Home", isDirectory: true)
        let url = try tone(projectFolder)
        let db = try database(dir)
        _ = try await seedBounce(db, projectFolder: projectFolder, bounce: url)

        let loader = StoredBounceAnalysisLoader(store: db.library)
        await loader.save(try BounceAnalyzer.analyze(url, peakBuckets: 2_000))
        #expect(await loader.analysis(for: url) != nil)

        // Same name, different audio — exactly what re-exporting a mix does.
        try FileManager.default.removeItem(at: url)
        _ = try tone(projectFolder, seconds: 2)

        #expect(
            await loader.analysis(for: url) == nil,
            "a changed file must be measured again, not served from the old analysis")
    }
}
