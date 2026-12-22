import Foundation
import Testing
@testable import ShelfCore

@Suite("Waveform peaks file")
struct WaveformPeaksFileTests {
    static func peaks(
        channels: Int,
        buckets: Int,
        framesPerBucket: Int = 512,
        seed: Float = 0.1
    ) -> WaveformPeaks {
        var minimums: [[Float]] = []
        var maximums: [[Float]] = []
        for channel in 0..<channels {
            var lows = [Float](repeating: 0, count: buckets)
            var highs = [Float](repeating: 0, count: buckets)
            for bucket in 0..<buckets {
                let phase = Float(bucket) * seed + Float(channel)
                lows[bucket] = -abs(sin(phase))
                highs[bucket] = abs(cos(phase))
            }
            minimums.append(lows)
            maximums.append(highs)
        }
        return WaveformPeaks(
            channelCount: channels,
            framesPerBucket: framesPerBucket,
            minimums: minimums,
            maximums: maximums)
    }

    @discardableResult
    static func withTempDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-peaks-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    @Test func aStereoEnvelopeRoundTripsThroughAFileExactly() throws {
        let original = Self.peaks(channels: 2, buckets: 2000)
        try Self.withTempDirectory { directory in
            let url = directory
                .appendingPathComponent("nested", isDirectory: true)
                .appendingPathComponent("a.peaks")
            try WaveformPeaksFile.write(original, to: url)
            let decoded = try WaveformPeaksFile.read(url)
            #expect(decoded == original)
            #expect(decoded.minimums[1][1999] == original.minimums[1][1999])

            // 24-byte header plus 2 channels x 2000 buckets x 2 extremes x 4 bytes.
            let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber
            #expect(size?.intValue == 24 + 32_000)
        }
    }

    @Test func aMonoEnvelopeRoundTrips() throws {
        let original = Self.peaks(channels: 1, buckets: 7, framesPerBucket: 1)
        let decoded = try WaveformPeaksFile.decode(WaveformPeaksFile.encode(original))
        #expect(decoded == original)
        #expect(decoded.channelCount == 1)
        #expect(decoded.framesPerBucket == 1)
    }

    @Test func anEmptyEnvelopeRoundTrips() throws {
        let noBuckets = WaveformPeaks(
            channelCount: 2, framesPerBucket: 1, minimums: [[], []], maximums: [[], []])
        let decodedEmpty = try WaveformPeaksFile.decode(WaveformPeaksFile.encode(noBuckets))
        #expect(decodedEmpty == noBuckets)
        #expect(decodedEmpty.bucketCount == 0)

        let noChannels = WaveformPeaks(
            channelCount: 0, framesPerBucket: 0, minimums: [], maximums: [])
        #expect(try WaveformPeaksFile.decode(WaveformPeaksFile.encode(noChannels)) == noChannels)
    }

    @Test func extremeSampleValuesSurviveTheRoundTrip() throws {
        let original = WaveformPeaks(
            channelCount: 1,
            framesPerBucket: 64,
            minimums: [[-1.0, -0.000_000_119_209_29, -3.4028235e+38, 0]],
            maximums: [[1.0, 0.999_999_94, 3.4028235e+38, 0]])
        let decoded = try WaveformPeaksFile.decode(WaveformPeaksFile.encode(original))
        #expect(decoded.minimums == original.minimums)
        #expect(decoded.maximums == original.maximums)
    }

    @Test func aFileThatIsNotAPeaksFileIsRejected() throws {
        #expect(throws: WaveformPeaksFileError.notAPeaksFile) {
            try WaveformPeaksFile.decode(Data("not peaks at all, but long enough".utf8))
        }
        #expect(throws: WaveformPeaksFileError.notAPeaksFile) {
            try WaveformPeaksFile.decode(Data())
        }
    }

    @Test func aTruncatedFileIsRejectedRatherThanMisread() throws {
        let encoded = try WaveformPeaksFile.encode(Self.peaks(channels: 2, buckets: 100))
        for cut in [1, 4, 100, 400] {
            let truncated = encoded.prefix(encoded.count - cut)
            #expect(throws: (any Error).self) {
                try WaveformPeaksFile.decode(Data(truncated))
            }
        }
        // The header alone decodes to nothing: it must not be read as an empty envelope.
        #expect(throws: (any Error).self) {
            try WaveformPeaksFile.decode(Data(encoded.prefix(24)))
        }
        // Extra bytes are a mismatch too.
        var padded = encoded
        padded.append(contentsOf: [0, 0, 0, 0])
        #expect(throws: (any Error).self) { try WaveformPeaksFile.decode(padded) }
    }

    @Test func aHeaderFromANewerVersionIsRejected() throws {
        var encoded = try WaveformPeaksFile.encode(Self.peaks(channels: 1, buckets: 4))
        encoded[8] = 9
        #expect(throws: WaveformPeaksFileError.unsupportedVersion(9)) {
            try WaveformPeaksFile.decode(encoded)
        }
    }

    @Test func aHeaderClaimingTheWrongShapeIsRejected() throws {
        var encoded = try WaveformPeaksFile.encode(Self.peaks(channels: 2, buckets: 10))
        encoded[12] = 1
        #expect(throws: (any Error).self) { try WaveformPeaksFile.decode(encoded) }

        var buckets = try WaveformPeaksFile.encode(Self.peaks(channels: 2, buckets: 10))
        buckets[20] = 11
        #expect(throws: (any Error).self) { try WaveformPeaksFile.decode(buckets) }
    }

    @Test func peaksThatDoNotDescribeThemselvesAreNotWritten() {
        let ragged = WaveformPeaks(
            channelCount: 2,
            framesPerBucket: 4,
            minimums: [[0, 0, 0], [0, 0]],
            maximums: [[0, 0, 0], [0, 0, 0]])
        #expect(throws: (any Error).self) { try WaveformPeaksFile.encode(ragged) }

        let wrongChannelCount = WaveformPeaks(
            channelCount: 3, framesPerBucket: 4, minimums: [[0]], maximums: [[0]])
        #expect(throws: (any Error).self) { try WaveformPeaksFile.encode(wrongChannelCount) }
    }

    @Test func readingAMissingFileThrows() {
        Self.withTempDirectory { directory in
            #expect(throws: (any Error).self) {
                try WaveformPeaksFile.read(directory.appendingPathComponent("absent.peaks"))
            }
        }
    }

    // MARK: - Downsampling

    @Test func downsamplingKeepsTheLoudestAndQuietestOfEachGroup() {
        // One spike in bucket 7 of 100: averaging would bury it, taking extremes must not.
        var lows = [Float](repeating: -0.1, count: 100)
        var highs = [Float](repeating: 0.1, count: 100)
        lows[7] = -0.93
        highs[7] = 0.87
        let source = WaveformPeaks(
            channelCount: 1, framesPerBucket: 100, minimums: [lows], maximums: [highs])

        let reduced = WaveformPeaksFile.downsample(source, toBuckets: 10)
        #expect(reduced.bucketCount == 10)
        #expect(reduced.minimums[0][0] == -0.93)
        #expect(reduced.maximums[0][0] == 0.87)
        for bucket in 1..<10 {
            #expect(reduced.minimums[0][bucket] == -0.1)
            #expect(reduced.maximums[0][bucket] == 0.1)
        }
        #expect(reduced.framesPerBucket == 1000)
    }

    @Test func downsamplingPreservesTheOverallExtremesAndTheChannelCount() {
        let source = Self.peaks(channels: 2, buckets: 2000, framesPerBucket: 512)
        let reduced = WaveformPeaksFile.downsample(source, toBuckets: 120)
        #expect(reduced.channelCount == 2)
        #expect(reduced.bucketCount == 120)
        #expect(reduced.minimums.count == 2)
        for channel in 0..<2 {
            #expect(reduced.minimums[channel].min() == source.minimums[channel].min())
            #expect(reduced.maximums[channel].max() == source.maximums[channel].max())
            // Every reduced bucket is inside the source's range: no value was invented.
            #expect(reduced.minimums[channel].max()! <= source.minimums[channel].max()!)
            #expect(reduced.maximums[channel].min()! >= source.maximums[channel].min()!)
        }
    }

    @Test func downsamplingCoversEverySourceBucketWhenTheyDoNotDivideEvenly() {
        // 7 buckets into 3: the spike in the last bucket must still land somewhere.
        let source = WaveformPeaks(
            channelCount: 1,
            framesPerBucket: 10,
            minimums: [[0, 0, 0, 0, 0, 0, -1]],
            maximums: [[0, 0, 0, 0, 0, 0, 1]])
        let reduced = WaveformPeaksFile.downsample(source, toBuckets: 3)
        #expect(reduced.bucketCount == 3)
        #expect(reduced.minimums[0].min() == -1)
        #expect(reduced.maximums[0].max() == 1)
    }

    @Test func askingForMoreBucketsThanThereAreReturnsTheSourceUnchanged() {
        let source = Self.peaks(channels: 2, buckets: 40)
        #expect(WaveformPeaksFile.downsample(source, toBuckets: 40) == source)
        #expect(WaveformPeaksFile.downsample(source, toBuckets: 4000) == source)
        #expect(WaveformPeaksFile.downsample(source, toBuckets: 0) == source)
        #expect(WaveformPeaksFile.downsample(source, toBuckets: -5) == source)

        let empty = WaveformPeaks(
            channelCount: 1, framesPerBucket: 1, minimums: [[]], maximums: [[]])
        #expect(WaveformPeaksFile.downsample(empty, toBuckets: 100) == empty)
    }

    @Test func downsamplingToOneBucketGivesTheWholeFilesExtremes() {
        let source = Self.peaks(channels: 1, buckets: 999)
        let reduced = WaveformPeaksFile.downsample(source, toBuckets: 1)
        #expect(reduced.bucketCount == 1)
        #expect(reduced.minimums[0][0] == source.minimums[0].min())
        #expect(reduced.maximums[0][0] == source.maximums[0].max())
    }

    @Test func aDownsampledEnvelopeStillRoundTrips() throws {
        let reduced = WaveformPeaksFile.downsample(
            Self.peaks(channels: 2, buckets: 2000), toBuckets: 120)
        #expect(try WaveformPeaksFile.decode(WaveformPeaksFile.encode(reduced)) == reduced)
    }
}
