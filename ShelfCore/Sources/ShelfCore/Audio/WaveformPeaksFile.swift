import Foundation

public enum WaveformPeaksFileError: Error, Equatable, Sendable, CustomStringConvertible {
    case notAPeaksFile
    case unsupportedVersion(UInt32)
    case malformedHeader(String)
    case wrongLength(expected: Int, actual: Int)
    case inconsistentPeaks(String)

    public var description: String {
        switch self {
        case .notAPeaksFile:
            return "not a Shelf peaks file"
        case .unsupportedVersion(let version):
            return "peaks file version \(version) is newer than this build understands"
        case .malformedHeader(let detail):
            return "malformed peaks header: \(detail)"
        case .wrongLength(let expected, let actual):
            return "peaks file is \(actual) bytes, expected \(expected)"
        case .inconsistentPeaks(let detail):
            return "inconsistent peaks: \(detail)"
        }
    }
}

/// The on-disk form of ``WaveformPeaks`` (DESIGN.md §4.9: peaks are cached beside the database).
///
/// A 2,000-bucket stereo envelope is 8,000 floats, so the payload is raw little-endian `Float32`
/// behind a fixed 24-byte header. The header is checked before anything is decoded: a file whose
/// magic, version or length does not match is rejected rather than read as garbage.
public enum WaveformPeaksFile {
    public static let fileExtension = "peaks"
    public static let currentVersion: UInt32 = 1

    /// `SHLFPEAK`.
    static let magic: [UInt8] = [0x53, 0x48, 0x4C, 0x46, 0x50, 0x45, 0x41, 0x4B]
    static let headerSize = 24
    static let maximumChannelCount = 64
    static let maximumBucketCount = 16_777_216

    public static func write(_ peaks: WaveformPeaks, to url: URL) throws {
        let data = try encode(peaks)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public static func read(_ url: URL) throws -> WaveformPeaks {
        try decode(Data(contentsOf: url, options: .mappedIfSafe))
    }

    public static func encode(_ peaks: WaveformPeaks) throws -> Data {
        let channelCount = peaks.channelCount
        let bucketCount = peaks.bucketCount
        guard channelCount >= 0, channelCount <= maximumChannelCount else {
            throw WaveformPeaksFileError.inconsistentPeaks("channelCount \(channelCount)")
        }
        guard peaks.framesPerBucket >= 0, peaks.framesPerBucket <= Int(UInt32.max) else {
            throw WaveformPeaksFileError.inconsistentPeaks("framesPerBucket \(peaks.framesPerBucket)")
        }
        guard bucketCount <= maximumBucketCount else {
            throw WaveformPeaksFileError.inconsistentPeaks("bucketCount \(bucketCount)")
        }
        guard peaks.minimums.count == channelCount, peaks.maximums.count == channelCount else {
            throw WaveformPeaksFileError.inconsistentPeaks(
                "\(peaks.minimums.count) min and \(peaks.maximums.count) max rows "
                    + "for \(channelCount) channels")
        }
        for row in peaks.minimums + peaks.maximums where row.count != bucketCount {
            throw WaveformPeaksFileError.inconsistentPeaks(
                "a row holds \(row.count) buckets, expected \(bucketCount)")
        }

        var data = Data(capacity: headerSize + channelCount * bucketCount * 2 * 4)
        data.append(contentsOf: magic)
        append(currentVersion, to: &data)
        append(UInt32(channelCount), to: &data)
        append(UInt32(peaks.framesPerBucket), to: &data)
        append(UInt32(bucketCount), to: &data)

        var words = [UInt32]()
        words.reserveCapacity(channelCount * bucketCount * 2)
        for row in peaks.minimums {
            for value in row { words.append(value.bitPattern.littleEndian) }
        }
        for row in peaks.maximums {
            for value in row { words.append(value.bitPattern.littleEndian) }
        }
        words.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        return data
    }

    public static func decode(_ data: Data) throws -> WaveformPeaks {
        guard data.count >= magic.count, Array(data.prefix(magic.count)) == magic else {
            throw WaveformPeaksFileError.notAPeaksFile
        }
        guard data.count >= headerSize else {
            throw WaveformPeaksFileError.malformedHeader("only \(data.count) bytes")
        }

        let header: (version: UInt32, channels: UInt32, framesPerBucket: UInt32, buckets: UInt32) =
            data.withUnsafeBytes { raw in
                (
                    UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt32.self)),
                    UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 12, as: UInt32.self)),
                    UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self)),
                    UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 20, as: UInt32.self))
                )
            }

        guard header.version == currentVersion else {
            throw WaveformPeaksFileError.unsupportedVersion(header.version)
        }
        let channelCount = Int(header.channels)
        let bucketCount = Int(header.buckets)
        guard channelCount <= maximumChannelCount else {
            throw WaveformPeaksFileError.malformedHeader("channelCount \(channelCount)")
        }
        guard bucketCount <= maximumBucketCount else {
            throw WaveformPeaksFileError.malformedHeader("bucketCount \(bucketCount)")
        }
        // `WaveformPeaks.bucketCount` reads the first channel's row, so a file claiming buckets
        // without channels could never decode back to what it described.
        guard channelCount > 0 || bucketCount == 0 else {
            throw WaveformPeaksFileError.malformedHeader("\(bucketCount) buckets across 0 channels")
        }

        let expected = headerSize + channelCount * bucketCount * 2 * 4
        guard data.count == expected else {
            throw WaveformPeaksFileError.wrongLength(expected: expected, actual: data.count)
        }

        var minimums = [[Float]]()
        var maximums = [[Float]]()
        minimums.reserveCapacity(channelCount)
        maximums.reserveCapacity(channelCount)
        data.withUnsafeBytes { raw in
            var offset = headerSize
            func readRow() -> [Float] {
                var row = [Float](repeating: 0, count: bucketCount)
                for index in 0..<bucketCount {
                    let word = UInt32(
                        littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                    row[index] = Float(bitPattern: word)
                    offset += 4
                }
                return row
            }
            for _ in 0..<channelCount { minimums.append(readRow()) }
            for _ in 0..<channelCount { maximums.append(readRow()) }
        }

        return WaveformPeaks(
            channelCount: channelCount,
            framesPerBucket: Int(header.framesPerBucket),
            minimums: minimums,
            maximums: maximums)
    }

    /// Combines adjacent buckets down to `toBuckets`, keeping the lowest min and the highest max of
    /// each group. A 120pt table row cannot show 2,000 buckets, and averaging instead of taking the
    /// extremes would flatten the transients that make a waveform recognisable.
    ///
    /// Returns the input unchanged when it already has `toBuckets` or fewer: there is nothing to
    /// invent, and stretching an envelope is the drawing code's job.
    public static func downsample(_ peaks: WaveformPeaks, toBuckets target: Int) -> WaveformPeaks {
        let source = peaks.bucketCount
        guard target > 0, source > target else { return peaks }
        guard peaks.minimums.count == peaks.maximums.count,
              peaks.minimums.allSatisfy({ $0.count == source }),
              peaks.maximums.allSatisfy({ $0.count == source })
        else { return peaks }

        var minimums = [[Float]]()
        var maximums = [[Float]]()
        minimums.reserveCapacity(peaks.minimums.count)
        maximums.reserveCapacity(peaks.maximums.count)

        for channel in peaks.minimums.indices {
            let sourceMin = peaks.minimums[channel]
            let sourceMax = peaks.maximums[channel]
            var lows = [Float](repeating: 0, count: target)
            var highs = [Float](repeating: 0, count: target)
            for bucket in 0..<target {
                let start = bucket * source / target
                let end = max(start + 1, (bucket + 1) * source / target)
                var low = sourceMin[start]
                var high = sourceMax[start]
                for index in (start + 1)..<end {
                    if sourceMin[index] < low { low = sourceMin[index] }
                    if sourceMax[index] > high { high = sourceMax[index] }
                }
                lows[bucket] = low
                highs[bucket] = high
            }
            minimums.append(lows)
            maximums.append(highs)
        }

        let widened = (Double(peaks.framesPerBucket) * Double(source) / Double(target)).rounded()
        return WaveformPeaks(
            channelCount: peaks.channelCount,
            framesPerBucket: max(1, Int(widened)),
            minimums: minimums,
            maximums: maximums)
    }

    private static func append(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}
