import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

@Suite("True peak, 4x oversampled")
struct TruePeakTests {
    static let rate = 48_000.0
    static let stereo = AudioFormat(sampleRate: rate, channelCount: 2)

    @Test func polyphaseFilterIsTheSymmetricBS1770Table() {
        #expect(TruePeakMeter.phases.count == 4)
        for phase in TruePeakMeter.phases { #expect(phase.count == 12) }
        // The 48-tap prototype is linear phase, so phase 3 is phase 0 reversed and 2 is 1 reversed.
        #expect(TruePeakMeter.phases[3] == TruePeakMeter.phases[0].reversed())
        #expect(TruePeakMeter.phases[2] == TruePeakMeter.phases[1].reversed())
        // Every published coefficient is an exact multiple of 1/8192, which catches a mistyped
        // digit anywhere in the table.
        for phase in TruePeakMeter.phases {
            for coefficient in phase {
                let scaled = coefficient * 8192
                #expect(abs(scaled - scaled.rounded()) < 1e-9, "\(coefficient) is not n/8192")
            }
        }
        // The published filter is a detection filter with passband ripple: the outer branches
        // sum to 8205/8192 and the inner ones to 7971/8192, not to exactly one.
        #expect(abs(TruePeakMeter.phases[0].reduce(0, +) - 8205.0 / 8192.0) < 1e-12)
        #expect(abs(TruePeakMeter.phases[3].reduce(0, +) - 8205.0 / 8192.0) < 1e-12)
        #expect(abs(TruePeakMeter.phases[1].reduce(0, +) - 7971.0 / 8192.0) < 1e-12)
        #expect(abs(TruePeakMeter.phases[2].reduce(0, +) - 7971.0 / 8192.0) < 1e-12)
    }

    /// The classic inter-sample peak: a tone at fs/4 with 45 degrees of phase is sampled only at
    /// +-A/sqrt(2), so the sample peak is 3.01 dB low and only interpolation finds the real one.
    @Test func findsAnInterSamplePeakTheSamplePeakMisses() {
        let tone = Signal.sine(
            frequency: Self.rate / 4,
            amplitude: pow(10.0, -6.0 / 20.0),
            sampleRate: Self.rate,
            seconds: 0.2,
            phase: .pi / 4
        )
        let (result, _) = Analysis.run([tone, tone], format: Self.stereo, blockPattern: [1024])

        #expect(abs(result.samplePeakDBFS - -9.0103) < 0.01)
        #expect(result.truePeakDBTP > result.samplePeakDBFS + 3.0)
        // BS.1770-4 allows the 4x filter about +-0.4 dB here; measured -5.917 dBTP.
        #expect(abs(result.truePeakDBTP - -6.0) < 0.4)
    }

    @Test func matchesTheSamplePeakForAWellSampledTone() {
        let tone = Signal.sine(frequency: 997, amplitude: pow(10.0, -6.0 / 20.0),
                               sampleRate: Self.rate, seconds: 0.5)
        let (result, _) = Analysis.run([tone, tone], format: Self.stereo, blockPattern: [4096])
        #expect(abs(result.samplePeakDBFS - -6.0) < 0.01)
        #expect(abs(result.truePeakDBTP - -6.0) < 0.1)
        #expect(result.truePeakDBTP >= result.samplePeakDBFS)
    }

    @Test func neverReportsLessThanTheSamplePeak() {
        // A single full-scale impulse: the interpolator spreads it, so the sample peak must win.
        var impulse = Signal.silence(sampleRate: Self.rate, seconds: 0.5)
        impulse[12_000] = 1.0
        let (result, _) = Analysis.run([impulse, impulse], format: Self.stereo, blockPattern: [777])
        #expect(abs(result.samplePeakDBFS - 0.0) < 1e-6)
        #expect(result.truePeakDBTP >= result.samplePeakDBFS)
    }

    /// A peak in the last few samples still has to be interpolated, which needs the flush of
    /// trailing zeros at finish().
    @Test func catchesAPeakInTheFinalSamples() {
        var signal = Signal.silence(sampleRate: Self.rate, seconds: 0.5)
        let count = signal.count
        signal[count - 2] = 0.5
        signal[count - 1] = -0.5
        let (result, _) = Analysis.run([signal, signal], format: Self.stereo, blockPattern: [4096])
        #expect(result.truePeakDBTP > result.samplePeakDBFS)
    }

    @Test func peakIsFoundWhateverTheBlockBoundaries() {
        let tone = Signal.sine(
            frequency: Self.rate / 4,
            amplitude: 0.5,
            sampleRate: Self.rate,
            seconds: 0.1,
            phase: .pi / 4
        )
        let reference = Analysis.run([tone, tone], format: Self.stereo, blockPattern: [4800]).0
        for pattern in [[1], [7], [13], [1009], [4799], [4801], [100_000], [1, 2, 3, 5, 7, 11]] {
            let other = Analysis.run([tone, tone], format: Self.stereo, blockPattern: pattern).0
            #expect(other.truePeakDBTP == reference.truePeakDBTP, "block pattern \(pattern)")
        }
    }
}
