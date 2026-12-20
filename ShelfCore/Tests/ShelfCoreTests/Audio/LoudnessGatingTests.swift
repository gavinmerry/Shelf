import Foundation
import Testing
@testable import ShelfCore

/// The gating arithmetic on its own, driven with hand-made block energies so both gate stages
/// are visible without generating audio.
@Suite("BS.1770 gating arithmetic")
struct LoudnessGatingTests {
    private func energy(forLUFS lufs: Double) -> Double {
        pow(10.0, (lufs - LoudnessGating.loudnessOffset) / 10.0)
    }

    @Test func energyAndLoudnessRoundTrip() {
        for level in [-70.0, -40.0, -23.0, -10.0, 0.0] {
            let round = LoudnessGating.loudness(meanSquare: energy(forLUFS: level))
            #expect(abs(round - level) < 1e-9)
        }
        #expect(LoudnessGating.loudness(meanSquare: 0) == -.infinity)
    }

    @Test func absoluteGateDropsBlocksAtOrBelowSeventyLUFS() {
        let blocks = [energy(forLUFS: -23), energy(forLUFS: -80), 0.0]
        #expect(abs(LoudnessGating.integratedLoudness(blockEnergies: blocks) - -23.0) < 1e-9)
        // Without the gate the mean of three blocks would read about -27.8.
        #expect(abs(LoudnessGating.ungatedLoudness(blockEnergies: blocks) - -23.0) < 1e-9)
    }

    @Test func relativeGateIsTenLUBelowTheUngatedMean() {
        // Half the blocks at -23, half at -50: the mean is -26.01, the relative gate -36.01,
        // which removes every -50 block.
        let blocks = Array(repeating: energy(forLUFS: -23), count: 50)
            + Array(repeating: energy(forLUFS: -50), count: 50)
        #expect(abs(LoudnessGating.ungatedLoudness(blockEnergies: blocks) - -26.0016) < 1e-3)
        #expect(abs(LoudnessGating.integratedLoudness(blockEnergies: blocks) - -23.0) < 1e-9)
    }

    @Test func blocksJustInsideTheRelativeGateAreKept() {
        // One block exactly 9 LU below a long run: inside the -10 LU gate, so it must count.
        let blocks = Array(repeating: energy(forLUFS: -20), count: 100) + [energy(forLUFS: -29)]
        let gated = LoudnessGating.integratedLoudness(blockEnergies: blocks)
        let ungated = LoudnessGating.ungatedLoudness(blockEnergies: blocks)
        #expect(abs(gated - ungated) < 1e-9)
        #expect(gated < -20.0)
    }

    @Test func noBlocksMeansNoLoudness() {
        #expect(LoudnessGating.integratedLoudness(blockEnergies: []) == -.infinity)
        #expect(LoudnessGating.ungatedLoudness(blockEnergies: []) == -.infinity)
        #expect(LoudnessGating.loudnessRange(shortTermEnergies: []) == 0)
    }

    @Test func rangeIsThePercentileSpreadOfTheGatedShortTermValues() {
        // 50 windows at -20 and 50 at -30: the 95th percentile sits in the loud group and the
        // 10th in the quiet one, giving 10 LU.
        let windows = Array(repeating: energy(forLUFS: -20), count: 50)
            + Array(repeating: energy(forLUFS: -30), count: 50)
        #expect(abs(LoudnessGating.loudnessRange(shortTermEnergies: windows) - 10.0) < 1e-9)
    }

    @Test func rangeUsesATwentyLUGate() {
        // -45 is more than 20 LU below the mean of the rest, so it must not widen the range.
        let windows = Array(repeating: energy(forLUFS: -20), count: 90)
            + Array(repeating: energy(forLUFS: -45), count: 10)
        #expect(LoudnessGating.loudnessRange(shortTermEnergies: windows) < 1e-9)
    }

    @Test func thresholdConstantsMatchTheStandard() {
        #expect(LoudnessGating.absoluteThresholdLUFS == -70.0)
        #expect(LoudnessGating.loudnessOffset == -0.691)
        #expect(abs(LoudnessGating.loudness(meanSquare: LoudnessGating.absoluteThresholdEnergy) - -70.0) < 1e-9)
    }
}
