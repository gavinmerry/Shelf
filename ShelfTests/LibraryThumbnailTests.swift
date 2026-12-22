import AppKit
import Foundation
import ShelfCore
import SwiftUI
import Testing
@testable import Shelf

/// A source the test drives by hand. An actor so the cache's loads really do cross an isolation
/// boundary, as they do against the database.
private actor FakeThumbnailSource: LibraryThumbnailSource {
    private var envelopes: [Int64: WaveformEnvelope]
    private var calls = 0

    init(_ envelopes: [Int64: WaveformEnvelope] = [:]) {
        self.envelopes = envelopes
    }

    func thumbnail(projectID: Int64) -> WaveformEnvelope? {
        calls += 1
        return envelopes[projectID]
    }

    func put(_ envelope: WaveformEnvelope?, for projectID: Int64) {
        envelopes[projectID] = envelope
    }

    func callCount() -> Int { calls }
}

private func makeEnvelope(_ magnitudes: [Float] = [0.1, 0.9, 0.4, 1.0]) -> WaveformEnvelope {
    WaveformEnvelope(magnitudes: magnitudes, duration: 219, peakMagnitude: 1)
}

private func makeRow(id: Int64, bounceCount: Int) -> LibraryRow {
    let summary = LibraryStore.ProjectSummary(
        project: ProjectRecord(
            id: id,
            folderPath: "/private/tmp/shelf-thumbnail/\(id)",
            displayName: "Project \(id)"),
        bounceCount: bounceCount)
    return LibraryRow(summary)!
}

@MainActor
@Suite("Library row thumbnails")
struct LibraryThumbnailCacheTests {
    @Test("A project with stored peaks gets an envelope, loaded once")
    func loadsAndCaches() async throws {
        let source = FakeThumbnailSource([7: makeEnvelope()])
        let cache = LibraryThumbnailCache(recheckInterval: nil)
        cache.connect(to: source)

        let first = await cache.thumbnail(for: makeRow(id: 7, bounceCount: 1))
        let second = await cache.thumbnail(for: makeRow(id: 7, bounceCount: 1))

        #expect(first.envelope != nil)
        #expect(first.envelope?.magnitudes == [0.1, 0.9, 0.4, 1.0])
        #expect(second == first)
        #expect(await source.callCount() == 1)
        #expect(cache.known(projectID: 7) == first)
    }

    @Test("A bounce with no stored analysis shows nothing, and is never reported as measuring")
    func unanalysedBounceIsMissing() async throws {
        let cache = LibraryThumbnailCache(recheckInterval: nil)
        cache.connect(to: FakeThumbnailSource())

        let thumbnail = await cache.thumbnail(for: makeRow(id: 3, bounceCount: 1))

        #expect(thumbnail == .missing)
        #expect(thumbnail.envelope == nil)
    }

    @Test("A project with no bounce at all never reaches the database")
    func projectWithoutBounceIsNotLookedUp() async throws {
        let source = FakeThumbnailSource([4: makeEnvelope()])
        let cache = LibraryThumbnailCache(recheckInterval: nil)
        cache.connect(to: source)

        let thumbnail = await cache.thumbnail(for: makeRow(id: 4, bounceCount: 0))

        #expect(thumbnail == .missing)
        #expect(await source.callCount() == 0)
    }

    /// The first import analyses the library in the background, so a row that found nothing has
    /// to pick the waveform up by itself. Without this the thumbnails only appeared on relaunch.
    @Test("A row that found nothing asks again once the analysis lands")
    func missingRowsAreRechecked() async throws {
        let source = FakeThumbnailSource()
        let cache = LibraryThumbnailCache(recheckInterval: .milliseconds(20))
        cache.connect(to: source)

        #expect(await cache.thumbnail(projectID: 9) == .missing)
        let generation = cache.generation

        await source.put(makeEnvelope(), for: 9)
        var waited = 0
        while cache.generation == generation, waited < 200 {
            try await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
        #expect(cache.generation != generation, "The cache never re-checked the missing row")
        #expect(cache.known(projectID: 9) == nil, "A re-check has to drop what it knew")

        let thumbnail = await cache.thumbnail(projectID: 9)
        #expect(thumbnail.envelope?.magnitudes == [0.1, 0.9, 0.4, 1.0])
    }

    @Test("Rows asking at the same time share one load")
    func concurrentAsksShareOneLoad() async throws {
        let source = FakeThumbnailSource([2: makeEnvelope()])
        let cache = LibraryThumbnailCache(recheckInterval: nil)
        cache.connect(to: source)

        async let a = cache.thumbnail(projectID: 2)
        async let b = cache.thumbnail(projectID: 2)
        let results = await [a, b]

        #expect(results[0].envelope != nil)
        #expect(results[0] == results[1])
        #expect(await source.callCount() == 1)
    }
}

/// The view itself: it has to paint when there are peaks and paint nothing when there are not.
/// Asserting only "no spinner" would pass either way, which is the bug that started this work.
@MainActor
@Suite("Library thumbnail drawing")
struct LibraryWaveformThumbnailTests {
    @Test("Peaks are drawn")
    func drawsPeaks() throws {
        let painted = try paintedPixels(
            LibraryWaveformThumbnail(
                envelope: PlayerPreviewData.envelope(),
                projectName: "Night Bus Home"))
        #expect(painted > 100, "The thumbnail drew \(painted) pixels")
    }

    @Test("Nothing stored draws nothing")
    func drawsNothingWithoutPeaks() throws {
        #expect(try paintedPixels(
            LibraryWaveformThumbnail(envelope: nil, projectName: "Not analysed")) == 0)
    }

    /// An envelope of digital silence still has buckets, so it draws the flat line that says
    /// "this bounce is silent" rather than disappearing like an unanalysed one.
    @Test("A silent bounce draws a flat line, not nothing")
    func drawsSilenceAsALine() throws {
        let silence = WaveformEnvelope(
            magnitudes: [Float](repeating: 0, count: 64),
            duration: 10,
            peakMagnitude: 0)
        #expect(try paintedPixels(
            LibraryWaveformThumbnail(envelope: silence, projectName: "Silent")) > 0)
    }

    /// Pixels the view painted over a black backdrop. Counting colour rather than alpha, because
    /// whether `ImageRenderer` hands back a transparent or an opaque bitmap is its own business.
    private func paintedPixels(_ view: some View) throws -> Int {
        let renderer = ImageRenderer(content: view.background(Color.black))
        renderer.scale = 1
        let image = try #require(renderer.cgImage, "The thumbnail rendered no image at all")

        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(
            CGContext(
                data: &pixels,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        return stride(from: 0, to: pixels.count, by: 4).reduce(into: 0) { count, index in
            let brightest = max(pixels[index], pixels[index + 1], pixels[index + 2])
            if brightest > 20 { count += 1 }
        }
    }
}

/// The production source, against a real database and a real peaks file.
@Suite("Stored peaks feed the Library thumbnails")
struct StoredPeaksThumbnailSourceTests {
    @Test("Reads back the peaks the analyser stored for the newest bounce")
    func readsStoredPeaks() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("thumbnail-source-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let database = try ShelfDatabase(fileURL: folder.appendingPathComponent("library.db"))
        let store = database.library
        let project = folder.appendingPathComponent("Night Bus Home", isDirectory: true)
        let newest = project.appendingPathComponent("mix v4.wav").path
        let older = project.appendingPathComponent("mix v3.wav").path
        let projectID = try await store.save(
            ProjectScanInput(
                folderPath: project.path,
                displayName: "Night Bus Home",
                bounces: [
                    BounceRecord(path: older, size: 10, mtime: 100),
                    BounceRecord(path: newest, size: 20, mtime: 200),
                ]))

        let bounces = try await store.bounces(projectID: projectID)
        let newestID = try #require(bounces.first { $0.path == newest }?.id)
        // Loud on the left, quiet on the right, so downsampling cannot be confused with noise.
        let buckets = 2_000
        let shape = (0..<buckets).map { Float($0) < Float(buckets) / 2 ? Float(0.9) : Float(0.05) }
        let peaksPath = try store.writePeaks(
            WaveformPeaks(
                channelCount: 1,
                framesPerBucket: 512,
                minimums: [shape.map { -$0 }],
                maximums: [shape]),
            hash: String(repeating: "a", count: 64))
        try await store.saveBounceAnalysis(
            StoredBounceAnalysis(
                hash: String(repeating: "a", count: 64),
                duration: 219,
                sampleRate: 44_100,
                peaksPath: peaksPath),
            bounceID: newestID)

        let source = StoredPeaksThumbnailSource(store: store, buckets: 64)
        let envelope = try #require(await source.thumbnail(projectID: projectID))

        #expect(envelope.magnitudes.count == 64)
        #expect(envelope.duration == 219)
        #expect(envelope.magnitudes[0] > 0.9, "The loud half should be at full scale")
        #expect(envelope.magnitudes[63] < 0.2, "The quiet half should stay quiet")
    }

    @Test("A bounce with no stored analysis yields nothing to draw")
    func unanalysedBounceYieldsNothing() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("thumbnail-source-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let database = try ShelfDatabase(fileURL: folder.appendingPathComponent("library.db"))
        let store = database.library
        let project = folder.appendingPathComponent("Glasshouse", isDirectory: true)
        let projectID = try await store.save(
            ProjectScanInput(
                folderPath: project.path,
                displayName: "Glasshouse",
                bounces: [
                    BounceRecord(path: project.appendingPathComponent("rough.wav").path,
                                 size: 10, mtime: 100),
                ]))

        #expect(await StoredPeaksThumbnailSource(store: store).thumbnail(projectID: projectID) == nil)
    }
}
