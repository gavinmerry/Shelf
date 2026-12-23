import Foundation
import Testing

import ShelfCore

/// The fixed-Huffman encoder, checked against implementations that are not it.
///
/// This is the riskiest code in Shelf: a bug lands as a set Live refuses to open, and writing a set
/// is the one thing Shelf does to a project at all (DESIGN.md §1). Proving a round trip through
/// Shelf's own reader would prove very little — a shared misunderstanding of RFC 1951 would cancel
/// out — so everything here decodes with something else:
///
/// - `ALSGunzip`, which is Foundation's zlib (`NSData.decompressed(using: .zlib)`), not Shelf code.
/// - `/usr/bin/gzip`, a separate program again, as the second opinion.
///
/// The inputs are chosen to walk the parts of the format a naive encoder gets wrong: the 144/255
/// code-length boundary, the shortest and longest match, the furthest distance, and the sizes
/// either side of a block boundary.
/// The time limit is not about speed — the suite runs in about ten seconds. It is so that a
/// subprocess that stops responding fails *this suite* in five minutes with a message naming it,
/// rather than hanging until the job's own 45-minute timeout cancels everything and reports
/// nothing. That is exactly what happened once, and a cancelled job tells you nothing about why.
@Suite("ALS deflate writer", .timeLimit(.minutes(5)))
struct ALSDeflateTests {
    // MARK: - Decoding with something that is not Shelf

    /// Runs a gzip container through `/usr/bin/gzip -d`. Nil if gzip is not where it should be,
    /// so this degrades to "not checked" rather than failing for the wrong reason.
    ///
    /// **Files, not pipes.** The obvious shape — write stdin on a background queue while blocking
    /// on `readToEnd()` — deadlocks whenever that background write does not get to run: gzip then
    /// waits on stdin for ever and the read never returns. `swift test` runs suites in parallel,
    /// so on a core-constrained CI runner `DispatchQueue.global()` can be saturated by the other
    /// suites and the write is starved, which is a hang that does not reproduce on a fast machine
    /// with cores to spare. A file redirect has no buffer to fill and nothing to schedule, so it
    /// cannot deadlock however loaded the machine is.
    static func systemGunzip(_ container: Data) throws -> Data? {
        let gzip = URL(fileURLWithPath: "/usr/bin/gzip")
        guard FileManager.default.isExecutableFile(atPath: gzip.path) else { return nil }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("shelf-gunzip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let inputURL = folder.appendingPathComponent("in.gz")
        let outputURL = folder.appendingPathComponent("out")
        let errorURL = folder.appendingPathComponent("err")
        try container.write(to: inputURL)
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)

        let outputHandle = try FileHandle(forWritingTo: outputURL)
        let errorHandle = try FileHandle(forWritingTo: errorURL)
        defer {
            try? outputHandle.close()
            try? errorHandle.close()
        }

        let process = Process()
        process.executableURL = gzip
        process.arguments = ["-d", "-c", inputURL.path]
        process.standardOutput = outputHandle
        process.standardError = errorHandle
        try process.run()
        process.waitUntilExit()

        let decoded = try Data(contentsOf: outputURL)
        let stderr = (try? Data(contentsOf: errorURL)) ?? Data()

        guard process.terminationStatus == 0 else {
            Issue.record("""
                gzip -d rejected the stream (status \(process.terminationStatus)): \
                \(String(data: stderr, encoding: .utf8) ?? "")
                """)
            return Data()
        }
        return decoded
    }

    /// Compresses, then decodes with both foreign decoders and insists all three agree.
    static func expectRoundTrip(
        _ payload: Data,
        _ label: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let container = ALSGzip.compress(payload)
        #expect(
            try ALSGunzip.decompress(container) == payload,
            "zlib disagreed for \(label)", sourceLocation: sourceLocation)
        if let viaGzip = try systemGunzip(container) {
            #expect(
                viaGzip == payload,
                "gzip -d disagreed for \(label)", sourceLocation: sourceLocation)
        }
    }

    // MARK: - Material

    /// Repetitive, so there is something for LZ77 to find — unlike the random bytes the stored-block
    /// tests use, which deliberately defeat it.
    static func xmlish(_ approximateCount: Int) -> Data {
        var text = ""
        var index = 0
        while text.utf8.count < approximateCount {
            text += """
                <AudioClip Id="\(index)"><SampleRef><FileRef>\
                <RelativePathType Value="3" /><RelativePath Value="Samples/Imported" />\
                <Path Value="/Users/someone/Music/Ableton/Project/Samples/take\(index).wav" />\
                <OriginalFileSize Value="\(index * 1024)" />\
                </FileRef></SampleRef></AudioClip>
                """
            index += 1
        }
        return Data(text.utf8)
    }

    // MARK: - The fixtures, which are the real target

    @Test("Every fixture set round trips through a decoder that is not Shelf's")
    func everyFixtureSetRoundTripsThroughForeignDecoders() throws {
        for url in ALSFixtures.allSetsOldestFirst {
            let xml = try ALSGunzip.decompress(Data(contentsOf: url))
            try Self.expectRoundTrip(xml, url.lastPathComponent)
        }
    }

    /// The point of GitHub #40. Stored blocks made a rewritten set about 4x what Live writes.
    @Test("A rewritten set is close to the size Live writes, not four times it")
    func rewrittenSetsAreNotFourTimesTheSize() throws {
        for url in ALSFixtures.allSetsOldestFirst {
            let original = try Data(contentsOf: url)
            let xml = try ALSGunzip.decompress(original)
            let rewritten = ALSGzip.compress(xml)

            // Against the raw XML: a stored block is ~1.0x, so anything well under proves the
            // back-references are being emitted at all. The bound is loose because how far under
            // varies a lot by set — the two 6.5 MB sets here reach 0.61 where the smaller ones
            // reach 0.33, and that spread is the input's, not the encoder's.
            let ofPlain = Double(rewritten.count) / Double(xml.count)
            #expect(
                ofPlain < 0.7,
                "\(url.lastPathComponent): \(rewritten.count) of \(xml.count) plain = \(ofPlain)")

            // And against what Live itself produced, which is dynamic Huffman and the bar to be
            // judged near. Fixed tables and a greedy matcher will not beat it.
            let ofLive = Double(rewritten.count) / Double(original.count)
            #expect(
                ofLive < 1.6,
                "\(url.lastPathComponent): \(rewritten.count) vs Live's \(original.count) = \(ofLive)")
            print("""
                [shelf] DEFLATE \(url.lastPathComponent): plain \(xml.count), \
                Live \(original.count), Shelf \(rewritten.count) \
                (\(String(format: "%.2f", ofLive))x Live)
                """)
        }
    }

    // MARK: - The format's edges

    @Test("Round trips the shapes an encoder gets wrong")
    func roundTripsTheAwkwardShapes() throws {
        // The 143/144 boundary is where the fixed table changes from 8-bit to 9-bit codes.
        let lowBytes = Data((0...143).map { UInt8($0) })
        let highBytes = Data((144...255).map { UInt8($0) })

        try Self.expectRoundTrip(Data(), "empty")
        try Self.expectRoundTrip(Data([0x00]), "one zero byte")
        try Self.expectRoundTrip(Data([0xFF]), "one high byte")
        try Self.expectRoundTrip(Data([0x41, 0x41]), "two bytes, below the minimum match")
        try Self.expectRoundTrip(Data([0x41, 0x41, 0x41]), "exactly the minimum match")
        try Self.expectRoundTrip(lowBytes, "every 8-bit literal")
        try Self.expectRoundTrip(highBytes, "every 9-bit literal")
        try Self.expectRoundTrip(lowBytes + highBytes, "across the code-length boundary")
        try Self.expectRoundTrip(Data(repeating: 0x5A, count: 1), "one repeated byte")
        try Self.expectRoundTrip(Data(repeating: 0x5A, count: 2), "two repeated bytes")
        // A long run is the overlapping-match case: distance 1, length 258, over and over.
        try Self.expectRoundTrip(Data(repeating: 0x5A, count: 70_000), "a 70 KB run of one byte")
        // Every byte value, so no literal code goes untested.
        try Self.expectRoundTrip(Data((0...255).map { UInt8($0) }), "every byte value once")
    }

    @Test("Round trips the longest match and the furthest distance")
    func roundTripsTheMatchExtremes() throws {
        // 258 is the longest length a single length code can express.
        let longestMatch = Data(repeating: 0x7E, count: ALSDeflateLimits.maximumMatch)
        try Self.expectRoundTrip(longestMatch + longestMatch, "two maximum-length matches")

        // A match at the very edge of the 32 KiB window: identical ends, unique middle.
        let marker = Data("UNIQUE-MARKER-FOR-THE-WINDOW-EDGE".utf8)
        var filler = Data()
        var seed: UInt64 = 0xBEEF
        while filler.count < ALSDeflateLimits.windowSize - marker.count {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            filler.append(UInt8(truncatingIfNeeded: seed >> 33))
        }
        try Self.expectRoundTrip(marker + filler + marker, "a match at the window edge")
    }

    @Test("Round trips the sizes either side of a block boundary")
    func roundTripsAroundTheBlockBoundary() throws {
        let maximum = ALSGzip.maximumStoredBlockLength
        let source = Self.xmlish(maximum * 2 + 64)
        for count in [0, 1, maximum - 1, maximum, maximum + 1, maximum * 2, maximum * 2 + 64] {
            try Self.expectRoundTrip(Data(source.prefix(count)), "size \(count)")
        }
    }

    // MARK: - The size choice

    @Test("Incompressible input falls back to stored rather than growing")
    func incompressibleInputNeverGrows() throws {
        // Random bytes give fixed Huffman nothing to find, and the 144–255 half of them costs nine
        // bits where a stored block costs eight — so compressing would make it bigger.
        var seed: UInt64 = 0x1234_5678
        var random = Data()
        while random.count < 200_000 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            random.append(UInt8(truncatingIfNeeded: seed >> 33))
        }

        let container = ALSGzip.compress(random)
        let storedSize = 10 + 5 * (random.count / ALSGzip.maximumStoredBlockLength + 1)
            + random.count + 8
        #expect(
            container.count <= storedSize,
            "\(container.count) bytes for \(random.count) random; stored would be \(storedSize)")
        try Self.expectRoundTrip(random, "200 KB of random bytes")
    }

    @Test("Compressible input is actually compressed")
    func compressibleInputIsCompressed() throws {
        let payload = Self.xmlish(400_000)
        let container = ALSGzip.compress(payload)
        #expect(
            container.count < payload.count / 2,
            "\(container.count) bytes for \(payload.count) of repetitive XML")
        try Self.expectRoundTrip(payload, "400 KB of repetitive XML")
    }

    @Test("Output is still deterministic")
    func outputIsDeterministic() {
        let payload = Self.xmlish(120_000)
        #expect(ALSGzip.compress(payload) == ALSGzip.compress(payload))
    }
}

/// `ALSDeflate` is internal to the package, so its limits are restated here rather than reaching
/// into it with `@testable` — these are RFC 1951's numbers, not Shelf's, and a test that read them
/// from the encoder could not catch the encoder getting them wrong.
enum ALSDeflateLimits {
    static let maximumMatch = 258
    static let windowSize = 32_768
}
