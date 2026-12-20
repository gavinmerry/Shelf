import Foundation
@testable import ShelfCore

/// Synthetic test material. BS.1770 compliance is verified with tones, not audio files, so
/// everything the loudness tests need is generated here.
enum Signal {
    static func sine(
        frequency: Double,
        amplitude: Double,
        sampleRate: Double,
        seconds: Double,
        phase: Double = 0
    ) -> [Float] {
        let count = Int(sampleRate * seconds)
        var out = [Float](repeating: 0, count: count)
        let step = 2.0 * Double.pi * frequency / sampleRate
        for i in 0..<count {
            out[i] = Float(amplitude * sin(step * Double(i) + phase))
        }
        return out
    }

    static func silence(sampleRate: Double, seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(sampleRate * seconds))
    }

    /// Deterministic uniform noise so the correlation tests cannot flake.
    static func noise(sampleRate: Double, seconds: Double, seed: UInt64) -> [Float] {
        var state = seed &* 6364136223846793005 &+ 1442695040888963407
        let count = Int(sampleRate * seconds)
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let unit = Double(state >> 11) / Double(1 << 53)
            out[i] = Float(unit * 2.0 - 1.0)
        }
        return out
    }

    /// Peak amplitude for a 997 Hz stereo tone that should read `lufs` LUFS. The K-weighting
    /// gain at 997 Hz (+0.69101 dB) cancels the -0.691 offset and the +3.01 dB of summing two
    /// channels cancels the -3.01 dB of a sine's RMS, so the answer is simply 10^(lufs/20).
    static func stereoToneAmplitude(forLUFS lufs: Double) -> Double {
        pow(10.0, lufs / 20.0)
    }
}

enum Analysis {
    /// Pushes `channels` through an analyzer in blocks whose sizes cycle through `blockPattern`,
    /// which is how a real caller behaves: arbitrary, non-uniform block sizes.
    static func run(
        _ channels: [[Float]],
        format: AudioFormat,
        blockPattern: [Int],
        peakBuckets: Int = 2000,
        expectedFrameCount: Int? = nil
    ) -> (LoudnessResult, WaveformPeaks) {
        let analyzer = LoudnessAnalyzer(
            format: format,
            peakBuckets: peakBuckets,
            expectedFrameCount: expectedFrameCount
        )
        feed(analyzer, channels, blockPattern: blockPattern)
        return analyzer.finish()
    }

    static func feed(
        _ analyzer: LoudnessAnalyzer,
        _ channels: [[Float]],
        blockPattern: [Int]
    ) {
        precondition(!blockPattern.isEmpty)
        guard let frameCount = channels.first?.count, frameCount > 0 else { return }

        var storage: [UnsafeMutableBufferPointer<Float>] = []
        for channel in channels {
            let buffer = UnsafeMutableBufferPointer<Float>.allocate(capacity: frameCount)
            _ = buffer.initialize(fromContentsOf: channel)
            storage.append(buffer)
        }
        defer { for buffer in storage { buffer.deallocate() } }

        var offset = 0
        var step = 0
        while offset < frameCount {
            let size = min(max(1, blockPattern[step % blockPattern.count]), frameCount - offset)
            let views = storage.map { buffer -> UnsafeBufferPointer<Float> in
                UnsafeBufferPointer(rebasing: UnsafeBufferPointer(buffer)[offset..<(offset + size)])
            }
            analyzer.append(views, frameCount: size)
            offset += size
            step += 1
        }
    }
}

/// Locates the repository's read-only fixtures. `SHELF_FIXTURES` lets the same tests run from a
/// copy of the sources outside the repository.
enum AudioFixtures {
    static var fixturesRoot: URL? {
        if let override = ProcessInfo.processInfo.environment["SHELF_FIXTURES"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while url.path != "/" {
            let candidate = url.appendingPathComponent("fixtures", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("README.md").path) {
                return candidate
            }
            url = url.deletingLastPathComponent()
        }
        return nil
    }

    /// The one fixture audio file long enough for a 3 s short-term window: 24-bit stereo 44.1 kHz.
    static var vocalStemURL: URL? {
        fixturesRoot?
            .appendingPathComponent("Triple Point - UKG Idea 2/Samples/Processed/Stems", isDirectory: true)
            .appendingPathComponent(
                "RKU_RTJ5_70_songstarter_loop_tape_watch_me_vocal_top [2026-10-23 224128] (Vocals).wav"
            )
    }

    static var vocalStemExists: Bool {
        guard let url = vocalStemURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }
}

/// A minimal linear-PCM WAV reader. It lives in the test target on purpose: ShelfCore never
/// opens files, the app target decodes with AVFoundation, and the tests only need enough of the
/// format to push real samples through the analyzer.
enum TestWAV {
    struct File {
        var sampleRate: Double
        var channels: [[Float]]
        var frameCount: Int { channels.first?.count ?? 0 }
    }

    enum ReadError: Error { case malformed(String) }

    static func read(contentsOf url: URL) throws -> File {
        let data = try Data(contentsOf: url)
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> File {
        let bytes = [UInt8](data)
        func u32(_ at: Int) -> UInt32 {
            UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8
                | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        func u16(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
        func tag(_ at: Int) -> String { String(bytes: bytes[at..<(at + 4)], encoding: .ascii) ?? "" }

        guard bytes.count > 12, tag(0) == "RIFF", tag(8) == "WAVE" else {
            throw ReadError.malformed("not a RIFF/WAVE file")
        }

        var channelCount = 0
        var bitsPerSample = 0
        var sampleRate = 0.0
        var dataRange: Range<Int>?
        var cursor = 12
        while cursor + 8 <= bytes.count {
            let id = tag(cursor)
            let size = Int(u32(cursor + 4))
            let body = cursor + 8
            guard body + size <= bytes.count else { break }
            if id == "fmt " {
                channelCount = Int(u16(body + 2))
                sampleRate = Double(u32(body + 4))
                bitsPerSample = Int(u16(body + 14))
            } else if id == "data" {
                dataRange = body..<(body + size)
            }
            cursor = body + size + (size % 2)
        }

        guard let range = dataRange, channelCount > 0, sampleRate > 0 else {
            throw ReadError.malformed("missing fmt or data chunk")
        }
        let bytesPerSample = bitsPerSample / 8
        guard bytesPerSample == 2 || bytesPerSample == 3 else {
            throw ReadError.malformed("only 16- and 24-bit PCM are supported, got \(bitsPerSample)")
        }

        let frameCount = range.count / (bytesPerSample * channelCount)
        var channels = [[Float]](
            repeating: [Float](repeating: 0, count: frameCount),
            count: channelCount
        )
        let scale = Float(1.0 / pow(2.0, Double(bitsPerSample - 1)))
        var at = range.lowerBound
        for frame in 0..<frameCount {
            for channel in 0..<channelCount {
                var raw: Int32
                if bytesPerSample == 2 {
                    raw = Int32(Int16(bitPattern: u16(at)))
                } else {
                    let unsigned = UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8
                        | UInt32(bytes[at + 2]) << 16
                    raw = Int32(bitPattern: unsigned << 8) >> 8
                }
                channels[channel][frame] = Float(raw) * scale
                at += bytesPerSample
            }
        }
        return File(sampleRate: sampleRate, channels: channels)
    }
}
