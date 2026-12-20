import AVFoundation
import Foundation
import Testing
import ShelfCore
@testable import Shelf

/// Tests for the app-target audio layer (`Shelf/Audio/`).
///
/// Decoding only: nothing here opens an `AVAudioEngine`, so the suite does not need audio hardware
/// and never waits on playback. The one real file is the fixture's unused vocal stem, read-only;
/// everything else is generated into a temporary folder.
private enum AudioFixture {
    static var repositoryRoot: URL? {
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while url.path != "/" {
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("DESIGN.md").path) {
                return url
            }
            url = url.deletingLastPathComponent()
        }
        return nil
    }

    static var vocalStemURL: URL? {
        repositoryRoot?
            .appendingPathComponent("fixtures/Triple Point - UKG Idea 2/Samples/Processed/Stems", isDirectory: true)
            .appendingPathComponent(
                "RKU_RTJ5_70_songstarter_loop_tape_watch_me_vocal_top [2026-10-23 224128] (Vocals).wav"
            )
    }

    static var vocalStemExists: Bool {
        guard let url = vocalStemURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }
}

private enum GeneratedAudio {
    /// 997 Hz is the EBU test tone frequency; `Signal.stereoToneAmplitude` in ShelfCore's own tests
    /// pins the relationship this relies on.
    static func stereoTone(lufs: Double, seconds: Double, sampleRate: Double) -> [[Float]] {
        let amplitude = pow(10.0, lufs / 20.0)
        let count = Int(sampleRate * seconds)
        let step = 2.0 * Double.pi * 997.0 / sampleRate
        var channel = [Float](repeating: 0, count: count)
        for index in 0..<count {
            channel[index] = Float(amplitude * sin(step * Double(index)))
        }
        return [channel, channel]
    }

    static func write(
        _ channels: [[Float]],
        sampleRate: Double,
        to url: URL,
        settings: [String: Any]
    ) throws {
        let file = try AVAudioFile(
            forWriting: url,
            settings: settings,
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: AVAudioChannelCount(channels.count),
            interleaved: false
        )!
        let frames = AVAudioFrameCount(channels[0].count)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for (index, channel) in channels.enumerated() {
            channel.withUnsafeBufferPointer {
                buffer.floatChannelData![index].update(from: $0.baseAddress!, count: channel.count)
            }
        }
        try file.write(from: buffer)
    }

    static func pcmSettings(
        sampleRate: Double,
        channels: Int,
        bitDepth: Int,
        isFloat: Bool,
        bigEndian: Bool
    ) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: bitDepth,
            AVLinearPCMIsFloatKey: isFloat,
            AVLinearPCMIsBigEndianKey: bigEndian,
            AVLinearPCMIsNonInterleaved: false,
        ]
    }

    static func makeTemporaryDirectory() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-audio-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// Byte-level 24-bit PCM reader, deliberately independent of AVFoundation, mirroring the scaling
/// ShelfCore's own test WAV reader applies.
private enum RawWAV {
    enum Failure: Error { case unsupported(String) }

    static func readInt24Stereo(_ url: URL) throws -> [[Float]] {
        let bytes = [UInt8](try Data(contentsOf: url))
        func u32(_ at: Int) -> UInt32 {
            UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8
                | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24
        }
        func u16(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
        func tag(_ at: Int) -> String { String(bytes: bytes[at..<(at + 4)], encoding: .ascii) ?? "" }

        guard bytes.count > 12, tag(0) == "RIFF", tag(8) == "WAVE" else {
            throw Failure.unsupported("not RIFF/WAVE")
        }
        var channelCount = 0
        var bitsPerSample = 0
        var dataRange: Range<Int>?
        var cursor = 12
        while cursor + 8 <= bytes.count {
            let id = tag(cursor)
            let size = Int(u32(cursor + 4))
            let body = cursor + 8
            guard body + size <= bytes.count else { break }
            if id == "fmt " {
                channelCount = Int(u16(body + 2))
                bitsPerSample = Int(u16(body + 14))
            } else if id == "data" {
                dataRange = body..<(body + size)
            }
            cursor = body + size + (size % 2)
        }
        guard let range = dataRange, channelCount == 2, bitsPerSample == 24 else {
            throw Failure.unsupported("expected 24-bit stereo PCM")
        }

        let frameCount = range.count / (3 * channelCount)
        var channels = [[Float]](repeating: [Float](repeating: 0, count: frameCount), count: channelCount)
        let scale = Float(1.0 / 8_388_608.0)
        var at = range.lowerBound
        for frame in 0..<frameCount {
            for channel in 0..<channelCount {
                let unsigned = UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
                channels[channel][frame] = Float(Int32(bitPattern: unsigned << 8) >> 8) * scale
                at += 3
            }
        }
        return channels
    }
}

@Suite("Audio decode: generated material")
struct GeneratedAudioDecodeTests {
    @Test func bounceExtensionsMatchTheSpec() {
        #expect(AudioFileDecoder.bounceExtensions == ["wav", "aif", "aiff", "flac", "mp3", "m4a"])
        #expect(AudioFileDecoder.isBounceExtension(URL(fileURLWithPath: "/x/Mix.WAV")))
        #expect(!AudioFileDecoder.isBounceExtension(URL(fileURLWithPath: "/x/Mix.als")))
    }

    @Test func decodesAKnownToneAtTheLevelShelfCorePins() throws {
        let directory = try GeneratedAudio.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tone.wav")
        let channels = GeneratedAudio.stereoTone(lufs: -23.0, seconds: 6.0, sampleRate: 48_000)
        try GeneratedAudio.write(
            channels,
            sampleRate: 48_000,
            to: url,
            settings: GeneratedAudio.pcmSettings(
                sampleRate: 48_000, channels: 2, bitDepth: 32, isFloat: true, bigEndian: false
            )
        )

        let analysis = try BounceAnalyzer.analyze(url)
        #expect(analysis.properties.sampleRate == 48_000)
        #expect(analysis.properties.channelCount == 2)
        #expect(analysis.properties.frameCount == 288_000)
        #expect(abs(analysis.loudness.integratedLUFS - -23.0) < 0.1)
        #expect(abs(analysis.loudness.samplePeakDBFS - -23.0) < 0.1)
        #expect(analysis.loudness.correlation > 0.99)
        #expect(analysis.peaks.bucketCount > 1_900)
        #expect(analysis.peaks.bucketCount <= 2_000)
    }

    @Test func blockSizeDoesNotChangeTheAnswer() throws {
        let directory = try GeneratedAudio.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tone.wav")
        try GeneratedAudio.write(
            GeneratedAudio.stereoTone(lufs: -18.0, seconds: 4.0, sampleRate: 44_100),
            sampleRate: 44_100,
            to: url,
            settings: GeneratedAudio.pcmSettings(
                sampleRate: 44_100, channels: 2, bitDepth: 24, isFloat: false, bigEndian: false
            )
        )

        let reference = try BounceAnalyzer.analyze(url, blockFrames: 65_536)
        for blockFrames in [AVAudioFrameCount(1), 333, 4_096, 131_072] {
            let other = try BounceAnalyzer.analyze(url, blockFrames: blockFrames)
            #expect(other.loudness == reference.loudness, "blockFrames \(blockFrames)")
            #expect(other.peaks == reference.peaks, "blockFrames \(blockFrames)")
        }
    }

    @Test func decodesEveryContainerAVFoundationCanWrite() throws {
        let directory = try GeneratedAudio.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let channels = GeneratedAudio.stereoTone(lufs: -20.0, seconds: 5.0, sampleRate: 44_100)

        let cases: [(name: String, settings: [String: Any], lossy: Bool)] = [
            ("tone.wav", GeneratedAudio.pcmSettings(
                sampleRate: 44_100, channels: 2, bitDepth: 24, isFloat: false, bigEndian: false
            ), false),
            ("tone.aiff", GeneratedAudio.pcmSettings(
                sampleRate: 44_100, channels: 2, bitDepth: 24, isFloat: false, bigEndian: true
            ), false),
            ("tone.aif", GeneratedAudio.pcmSettings(
                sampleRate: 44_100, channels: 2, bitDepth: 16, isFloat: false, bigEndian: true
            ), false),
            ("tone.flac", [
                AVFormatIDKey: kAudioFormatFLAC,
                AVSampleRateKey: 44_100.0,
                AVNumberOfChannelsKey: 2,
            ], false),
            ("tone.m4a", [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100.0,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 192_000,
            ], true),
        ]

        for item in cases {
            let url = directory.appendingPathComponent(item.name)
            try GeneratedAudio.write(channels, sampleRate: 44_100, to: url, settings: item.settings)
            let analysis = try BounceAnalyzer.analyze(url)
            #expect(analysis.properties.sampleRate == 44_100, "\(item.name)")
            #expect(analysis.properties.channelCount == 2, "\(item.name)")
            let tolerance = item.lossy ? 1.0 : 0.15
            #expect(
                abs(analysis.loudness.integratedLUFS - -20.0) < tolerance,
                "\(item.name) read \(analysis.loudness.integratedLUFS) LUFS"
            )
            #expect(analysis.properties.frameCount > 44_100 * 4, "\(item.name)")
        }
    }

    @Test func rejectsFilesItCannotRead() throws {
        let directory = try GeneratedAudio.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("not-audio.wav")
        try Data("this is not a RIFF file".utf8).write(to: url)
        #expect(throws: AudioDecodeError.self) { try BounceAnalyzer.analyze(url) }
        #expect(throws: AudioDecodeError.self) {
            try BounceAnalyzer.analyze(directory.appendingPathComponent("missing.wav"))
        }
    }

    @Test func memoryStaysFlatAcrossALongFile() throws {
        let directory = try GeneratedAudio.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("long.wav")
        try GeneratedAudio.write(
            GeneratedAudio.stereoTone(lufs: -20.0, seconds: 120.0, sampleRate: 44_100),
            sampleRate: 44_100,
            to: url,
            settings: GeneratedAudio.pcmSettings(
                sampleRate: 44_100, channels: 2, bitDepth: 24, isFloat: false, bigEndian: false
            )
        )

        var blocks = 0
        var largestBlock = 0
        let decoded = try AudioFileDecoder.decode(url, blockFrames: 65_536) { _, frameCount in
            blocks += 1
            largestBlock = max(largestBlock, frameCount)
        }
        #expect(decoded.frameCount == 44_100 * 120)
        #expect(blocks >= 80)
        #expect(largestBlock <= 65_536)
    }

    @Test func decodeStopsWhenTheTaskIsCancelled() async throws {
        let directory = try GeneratedAudio.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tone.wav")
        try GeneratedAudio.write(
            GeneratedAudio.stereoTone(lufs: -20.0, seconds: 20.0, sampleRate: 44_100),
            sampleRate: 44_100,
            to: url,
            settings: GeneratedAudio.pcmSettings(
                sampleRate: 44_100, channels: 2, bitDepth: 24, isFloat: false, bigEndian: false
            )
        )

        let task = Task.detached { () -> Int in
            var blocks = 0
            _ = try AudioFileDecoder.decode(url, blockFrames: 512) { _, _ in
                blocks += 1
                // Hold on the first block until the test cancels, so the assertion is not a race.
                var spins = 0
                while blocks == 1, !Task.isCancelled, spins < 3_000 {
                    Thread.sleep(forTimeInterval: 0.001)
                    spins += 1
                }
            }
            return blocks
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func serviceAnalysesABatchInOrderAndSurvivesABadFile() async throws {
        let directory = try GeneratedAudio.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var urls: [URL] = []
        for index in 0..<6 {
            let url = directory.appendingPathComponent("tone-\(index).wav")
            try GeneratedAudio.write(
                GeneratedAudio.stereoTone(lufs: -23.0, seconds: 4.0, sampleRate: 44_100),
                sampleRate: 44_100,
                to: url,
                settings: GeneratedAudio.pcmSettings(
                    sampleRate: 44_100, channels: 2, bitDepth: 24, isFloat: false, bigEndian: false
                )
            )
            urls.append(url)
        }
        let broken = directory.appendingPathComponent("broken.wav")
        try Data("nope".utf8).write(to: broken)
        urls.insert(broken, at: 3)

        let results = await BounceAnalysisService(maxConcurrent: 2).analyze(urls)
        #expect(results.map(\.url) == urls)
        #expect(results.filter { (try? $0.result.get()) != nil }.count == 6)
        #expect((try? results[3].result.get()) == nil)
        for entry in results where entry.url != broken {
            let analysis = try entry.result.get()
            #expect(abs(analysis.loudness.integratedLUFS - -23.0) < 0.15)
        }
    }
}

@Suite("Audio decode: the real fixture stem", .enabled(if: AudioFixture.vocalStemExists))
struct FixtureStemDecodeTests {
    /// Numbers printed here are meant to be compared against ShelfCore's own measurement of the
    /// same file in `FixtureAudioTests`, which reads it with a hand-rolled WAV parser instead of
    /// AVFoundation.
    @Test func decodesTheStemAndMeasuresIt() throws {
        let url = try #require(AudioFixture.vocalStemURL)
        let analysis = try BounceAnalyzer.analyze(url)
        let loudness = analysis.loudness

        print("""
        --- fixture stem via AVAudioFile ---
        sampleRate       \(analysis.properties.sampleRate)
        channels         \(analysis.properties.channelCount)
        frames           \(analysis.properties.frameCount)
        duration         \(loudness.durationSeconds)
        integratedLUFS   \(loudness.integratedLUFS)
        shortTermMax     \(loudness.shortTermMaxLUFS)
        momentaryMax     \(loudness.momentaryMaxLUFS)
        loudnessRange    \(loudness.loudnessRange)
        truePeakDBTP     \(loudness.truePeakDBTP)
        samplePeakDBFS   \(loudness.samplePeakDBFS)
        correlation      \(loudness.correlation)
        buckets          \(analysis.peaks.bucketCount) @ \(analysis.peaks.framesPerBucket) frames
        """)

        #expect(analysis.properties.sampleRate == 44_100)
        #expect(analysis.properties.channelCount == 2)
        #expect(analysis.properties.frameCount == 151_201)
        // The same bounds ShelfCore's FixtureAudioTests asserts.
        #expect(loudness.integratedLUFS > -60)
        #expect(loudness.integratedLUFS < -6)
        #expect(loudness.shortTermMaxLUFS >= loudness.integratedLUFS - 10)
        #expect(loudness.truePeakDBTP >= loudness.samplePeakDBFS)
        #expect(loudness.truePeakDBTP < 0.5)
        #expect(loudness.loudnessRange >= 0)
        #expect(loudness.correlation > 0.5)
        #expect(analysis.peaks.bucketCount > 1_900)
        #expect(analysis.peaks.bucketCount <= 2_000)
    }

    /// AVFoundation's Int24 → Float32 conversion must agree with the plain `raw / 2^23` that
    /// ShelfCore's own test WAV reader uses, otherwise the app's numbers would not be comparable
    /// with the package's.
    @Test func avfoundationDecodeMatchesARawByteLevelDecode() throws {
        let url = try #require(AudioFixture.vocalStemURL)
        let viaAVFoundation = try BounceAnalyzer.analyze(url).loudness

        let channels = try RawWAV.readInt24Stereo(url)
        let analyzer = LoudnessAnalyzer(
            format: AudioFormat(sampleRate: 44_100, channelCount: 2),
            peakBuckets: 2_000,
            expectedFrameCount: channels[0].count
        )
        analyzer.append(channels)
        let viaRawBytes = analyzer.finish().0

        print("""
        --- same stem, raw 24-bit byte decode ---
        integratedLUFS   \(viaRawBytes.integratedLUFS)
        shortTermMax     \(viaRawBytes.shortTermMaxLUFS)
        momentaryMax     \(viaRawBytes.momentaryMaxLUFS)
        truePeakDBTP     \(viaRawBytes.truePeakDBTP)
        samplePeakDBFS   \(viaRawBytes.samplePeakDBFS)
        correlation      \(viaRawBytes.correlation)
        deltas vs AVFoundation: LUFS \(viaAVFoundation.integratedLUFS - viaRawBytes.integratedLUFS), \
        truePeak \(viaAVFoundation.truePeakDBTP - viaRawBytes.truePeakDBTP), \
        correlation \(viaAVFoundation.correlation - viaRawBytes.correlation)
        """)

        #expect(viaAVFoundation.frameCount == viaRawBytes.frameCount)
        #expect(abs(viaAVFoundation.integratedLUFS - viaRawBytes.integratedLUFS) < 0.01)
        #expect(abs(viaAVFoundation.shortTermMaxLUFS - viaRawBytes.shortTermMaxLUFS) < 0.01)
        #expect(abs(viaAVFoundation.truePeakDBTP - viaRawBytes.truePeakDBTP) < 0.01)
        #expect(abs(viaAVFoundation.samplePeakDBFS - viaRawBytes.samplePeakDBFS) < 0.01)
        #expect(abs(viaAVFoundation.correlation - viaRawBytes.correlation) < 0.001)
    }

    /// The decoder must not touch the fixture.
    @Test func decodingLeavesTheFixtureUntouched() throws {
        let url = try #require(AudioFixture.vocalStemURL)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let before = try url.resourceValues(forKeys: keys)
        _ = try BounceAnalyzer.analyze(url)
        let after = try url.resourceValues(forKeys: keys)
        #expect(before.fileSize == after.fileSize)
        #expect(before.contentModificationDate == after.contentModificationDate)
    }
}

@Suite("Audio output devices")
struct AudioOutputDeviceTests {
    /// Enumeration must not require any particular hardware, so this only checks shape.
    @Test func enumerationIsWellFormed() {
        for device in AudioOutputDevices.available() {
            #expect(!device.id.isEmpty)
            #expect(!device.name.isEmpty)
            #expect(device.outputChannelCount > 0)
        }
        if let fallback = AudioOutputDevices.systemDefault() {
            #expect(!fallback.id.isEmpty)
        }
    }

    @Test func systemDefaultSelectionResolvesToNil() throws {
        #expect(try AudioOutputDevices.resolve(.systemDefault) == nil)
        #expect(throws: AudioOutputDeviceError.self) {
            try AudioOutputDevices.resolve(.device(uid: "no-such-device-uid"))
        }
    }
}
