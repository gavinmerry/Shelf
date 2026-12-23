import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

@Suite("Stereo correlation")
struct CorrelationTests {
    static let rate = 48_000.0
    static let stereo = AudioFormat(sampleRate: rate, channelCount: 2)

    private func correlation(_ left: [Float], _ right: [Float], blockPattern: [Int] = [1024]) -> Double {
        Analysis.run([left, right], format: Self.stereo, blockPattern: blockPattern).0.correlation
    }

    @Test func identicalChannelsCorrelatePerfectly() {
        let tone = Signal.sine(frequency: 440, amplitude: 0.5, sampleRate: Self.rate, seconds: 1)
        #expect(abs(correlation(tone, tone) - 1.0) < 1e-9)
    }

    @Test func invertedChannelsCorrelateNegatively() {
        let tone = Signal.sine(frequency: 440, amplitude: 0.5, sampleRate: Self.rate, seconds: 1)
        let inverted = tone.map { -$0 }
        #expect(abs(correlation(tone, inverted) - -1.0) < 1e-9)
    }

    @Test func uncorrelatedNoiseSitsNearZero() {
        let left = Signal.noise(sampleRate: Self.rate, seconds: 2, seed: 1)
        let right = Signal.noise(sampleRate: Self.rate, seconds: 2, seed: 999_983)
        let r = correlation(left, right)
        #expect(abs(r) < 0.02, "measured \(r)")
    }

    @Test func quadratureChannelsCorrelateNearZero() {
        // A sine against its own cosine: the textbook zero-correlation pair.
        let left = Signal.sine(frequency: 1000, amplitude: 0.5, sampleRate: Self.rate, seconds: 1)
        let right = Signal.sine(
            frequency: 1000, amplitude: 0.5, sampleRate: Self.rate, seconds: 1, phase: .pi / 2
        )
        #expect(abs(correlation(left, right)) < 1e-3)
    }

    @Test func oneSilentChannelCorrelatesToZero() {
        let tone = Signal.sine(frequency: 440, amplitude: 0.5, sampleRate: Self.rate, seconds: 1)
        let silent = Signal.silence(sampleRate: Self.rate, seconds: 1)
        #expect(correlation(tone, silent) == 0)
    }

    @Test func monoIsReportedAsFullyCorrelated() {
        let tone = Signal.sine(frequency: 440, amplitude: 0.5, sampleRate: Self.rate, seconds: 1)
        let mono = AudioFormat(sampleRate: Self.rate, channelCount: 1)
        let (result, _) = Analysis.run([tone], format: mono, blockPattern: [1024])
        #expect(result.correlation == 1.0)
    }

    @Test func halfInvertedSignalAveragesOut() {
        let tone = Signal.sine(frequency: 440, amplitude: 0.5, sampleRate: Self.rate, seconds: 2)
        let right = tone.enumerated().map { index, value in
            index < tone.count / 2 ? value : -value
        }
        #expect(abs(correlation(tone, right)) < 1e-3)
    }

    @Test func blockSizeDoesNotChangeTheAnswer() {
        let left = Signal.noise(sampleRate: Self.rate, seconds: 1, seed: 42)
        let right = Signal.noise(sampleRate: Self.rate, seconds: 1, seed: 43)
        let reference = correlation(left, right, blockPattern: [4800])
        for pattern in [[1], [7], [13], [1009], [4799], [4801], [1, 2, 3, 5, 7, 11, 13, 17]] {
            #expect(correlation(left, right, blockPattern: pattern) == reference, "pattern \(pattern)")
        }
    }
}
