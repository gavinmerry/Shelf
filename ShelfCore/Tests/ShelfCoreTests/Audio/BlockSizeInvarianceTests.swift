import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

/// The analyzer buffers into fixed 100 ms chunks, so every number must come out bit-identical
/// no matter how the caller carved up its blocks. Awkward sizes are the point: one frame at a
/// time, primes either side of the internal chunk, and blocks longer than the whole signal.
@Suite("Block-size invariance")
struct BlockSizeInvarianceTests {
    static let rate = 48_000.0
    static let stereo = AudioFormat(sampleRate: rate, channelCount: 2)

    static let patterns: [[Int]] = [
        [1],
        [2],
        [3],
        [7],
        [13],
        [1009],
        [4799],
        [4800],
        [4801],
        [9601],
        [240_000],
        [1, 2, 3, 5, 7, 11, 13, 17, 19, 23],
        [1, 4799, 2, 4801, 7],
    ]

    /// A 5 s signal that exercises every metric: a tone that changes level (gating and range),
    /// a different right channel (correlation) and an inter-sample peak.
    private static func signal() -> [[Float]] {
        let loud = Signal.sine(
            frequency: 997,
            amplitude: Signal.stereoToneAmplitude(forLUFS: -20),
            sampleRate: rate,
            seconds: 3
        )
        let quiet = Signal.sine(
            frequency: 997,
            amplitude: Signal.stereoToneAmplitude(forLUFS: -34),
            sampleRate: rate,
            seconds: 2
        )
        var left = loud + quiet
        let right = left.enumerated().map { $0.offset % 3 == 0 ? $0.element * 0.5 : $0.element }
        // An inter-sample peak near the end, plus a partial trailing 100 ms chunk.
        let nyquistish = Signal.sine(
            frequency: rate / 4, amplitude: 0.5, sampleRate: rate, seconds: 0.03, phase: .pi / 4
        )
        for (index, value) in nyquistish.enumerated() {
            left[left.count - nyquistish.count + index] = value
        }
        return [left, right]
    }

    @Test func everyMetricIsIdenticalAcrossBlockPatterns() {
        let channels = Self.signal()
        let reference = Analysis.run(
            channels, format: Self.stereo, blockPattern: [4800], expectedFrameCount: channels[0].count
        )
        for pattern in Self.patterns {
            let other = Analysis.run(
                channels, format: Self.stereo, blockPattern: pattern,
                expectedFrameCount: channels[0].count
            )
            #expect(other.0 == reference.0, "loudness differed for pattern \(pattern)")
            #expect(other.1 == reference.1, "peaks differed for pattern \(pattern)")
        }
    }

    /// Same again with a length that is not a whole number of 100 ms chunks, so the trailing
    /// partial chunk has to be handled identically too.
    @Test func aTrailingPartialChunkIsHandledTheSameWay() {
        var channels = Self.signal()
        channels[0].removeLast(1_237)
        channels[1].removeLast(1_237)
        let reference = Analysis.run(channels, format: Self.stereo, blockPattern: [4800])
        #expect(reference.0.frameCount == channels[0].count)
        for pattern in Self.patterns {
            let other = Analysis.run(channels, format: Self.stereo, blockPattern: pattern)
            #expect(other.0 == reference.0, "loudness differed for pattern \(pattern)")
            #expect(other.1 == reference.1, "peaks differed for pattern \(pattern)")
        }
    }

    @Test func oneFrameAtATimeStillMeasuresTheRightLoudness() {
        let tone = Signal.sine(
            frequency: 997,
            amplitude: Signal.stereoToneAmplitude(forLUFS: -23),
            sampleRate: Self.rate,
            seconds: 1
        )
        let (result, _) = Analysis.run([tone, tone], format: Self.stereo, blockPattern: [1])
        #expect(abs(result.integratedLUFS - -23.0) < 0.1)
        #expect(result.frameCount == 48_000)
    }

    @Test func aSingleBlockLongerThanTheWholeSignalWorks() {
        let tone = Signal.sine(
            frequency: 997,
            amplitude: Signal.stereoToneAmplitude(forLUFS: -23),
            sampleRate: Self.rate,
            seconds: 1
        )
        let (result, _) = Analysis.run([tone, tone], format: Self.stereo, blockPattern: [1_000_000])
        #expect(abs(result.integratedLUFS - -23.0) < 0.1)
        #expect(result.frameCount == 48_000)
    }

    @Test func emptyBlocksAreIgnored() {
        let analyzer = LoudnessAnalyzer(format: Self.stereo)
        analyzer.append([], frameCount: 0)
        analyzer.append([[], []])
        let (result, peaks) = analyzer.finish()
        #expect(result.frameCount == 0)
        #expect(result.integratedLUFS == -.infinity)
        #expect(peaks.bucketCount == 0)
    }

    @Test func nonStandardSampleRatesAreChunkedCorrectly() {
        // 44.1 kHz gives 4410 frames per 100 ms; 22.05 kHz gives 2205.
        for rate in [22_050.0, 44_100.0, 88_200.0, 96_000.0] {
            let format = AudioFormat(sampleRate: rate, channelCount: 2)
            let tone = Signal.sine(
                frequency: 997,
                amplitude: Signal.stereoToneAmplitude(forLUFS: -23),
                sampleRate: rate,
                seconds: 1
            )
            let reference = Analysis.run([tone, tone], format: format, blockPattern: [512]).0
            let awkward = Analysis.run([tone, tone], format: format, blockPattern: [1, 7, 4409]).0
            #expect(reference == awkward, "rate \(rate)")
            #expect(abs(reference.integratedLUFS - -23.0) < 0.1, "rate \(rate)")
        }
    }
}
