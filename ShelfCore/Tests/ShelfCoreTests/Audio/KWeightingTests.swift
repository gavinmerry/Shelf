import Foundation
import Testing
@testable import ShelfCore

@Suite("K-weighting pre-filter")
struct KWeightingTests {
    /// ITU-R BS.1770-4 Tables 1 and 2 (48 kHz only). The coefficients are derived at runtime so
    /// any sample rate works; this pins the derivation to the published numbers.
    @Test func matchesThePublished48kHzTables() {
        let shelf = KWeighting.shelf(sampleRate: 48_000)
        #expect(abs(shelf.b0 - 1.53512485958697) < 1e-12)
        #expect(abs(shelf.b1 - -2.69169618940638) < 1e-12)
        #expect(abs(shelf.b2 - 1.19839281085285) < 1e-12)
        #expect(abs(shelf.a1 - -1.69065929318241) < 1e-12)
        #expect(abs(shelf.a2 - 0.73248077421585) < 1e-12)

        let highPass = KWeighting.highPass(sampleRate: 48_000)
        #expect(highPass.b0 == 1.0)
        #expect(highPass.b1 == -2.0)
        #expect(highPass.b2 == 1.0)
        #expect(abs(highPass.a1 - -1.99004745483398) < 1e-11)
        #expect(abs(highPass.a2 - 0.99007225036621) < 1e-11)
    }

    /// Measured by running a tone through the real filter.
    private func measuredGainDB(frequency: Double, sampleRate: Double) -> Double {
        let input = Signal.sine(
            frequency: frequency,
            amplitude: 1.0,
            sampleRate: sampleRate,
            seconds: 2.0
        )
        var channel = KWeightingChannel(sampleRate: sampleRate)
        var output = [Double](repeating: 0, count: input.count)
        let energy = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { sink in
                channel.process(source.baseAddress!, into: sink.baseAddress!, count: input.count)
            }
        }
        // Skip the first 0.5 s so the RLB high-pass transient is out of the measurement.
        let skip = Int(sampleRate * 0.5)
        var tail = 0.0
        for i in skip..<output.count { tail += output[i] * output[i] }
        _ = energy
        let meanSquare = tail / Double(output.count - skip)
        return 10.0 * log10(meanSquare / 0.5)
    }

    /// +0.69101 dB at 997 Hz is what makes a stereo 997 Hz tone read its own dBFS peak level.
    @Test func gainAt997HzCancelsTheLoudnessOffset() {
        let gain = measuredGainDB(frequency: 997, sampleRate: 48_000)
        #expect(abs(gain - 0.6910140954660355) < 0.001)
        #expect(abs(gain + LoudnessGating.loudnessOffset) < 0.001)
    }

    /// Bilinear warping shifts the 997 Hz gain slightly with the sample rate, so each rate is
    /// pinned to the value the analogue prototype actually gives there.
    @Test(arguments: [
        (22_050.0, 0.720331),
        (44_100.0, 0.693776),
        (48_000.0, 0.691014),
        (88_200.0, 0.675340),
        (96_000.0, 0.673691),
    ])
    func isDerivedCorrectlyAtEverySupportedRate(rate: Double, expectedGainDB: Double) {
        let gain = measuredGainDB(frequency: 997, sampleRate: rate)
        #expect(abs(gain - expectedGainDB) < 0.005, "rate \(rate) measured \(gain)")
    }

    @Test func rlbStageRemovesLowFrequencies() {
        // 20 Hz sits well below the 38 Hz RLB corner and must be strongly attenuated.
        let gain = measuredGainDB(frequency: 20, sampleRate: 48_000)
        #expect(gain < -10.0)
    }
}
