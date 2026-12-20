import Foundation

/// The gating arithmetic of ITU-R BS.1770-4 §5 and EBU Tech 3342, over block *energies*
/// (channel-weighted mean square of the K-weighted signal).
enum LoudnessGating {
    /// The offset that calibrates mean square to LKFS in BS.1770.
    static let loudnessOffset = -0.691
    /// Absolute gate, -70 LUFS.
    static let absoluteThresholdLUFS = -70.0
    static let absoluteThresholdEnergy = pow(10.0, (absoluteThresholdLUFS - loudnessOffset) / 10.0)
    /// Relative gate for integrated loudness: -10 LU below the ungated mean.
    static let integratedRelativeFactor = 0.1
    /// Relative gate for LRA: -20 LU below the ungated mean.
    static let rangeRelativeFactor = 0.01

    static func loudness(meanSquare: Double) -> Double {
        meanSquare > 0 ? loudnessOffset + 10.0 * log10(meanSquare) : -.infinity
    }

    private static func mean(_ values: [Double]) -> Double {
        var total = 0.0
        for v in values { total += v }
        return total / Double(values.count)
    }

    /// Mean of the blocks that pass only the absolute gate, in LUFS. Exposed because it is what
    /// the relative gate is derived from and makes gating behaviour testable.
    static func ungatedLoudness(blockEnergies: [Double]) -> Double {
        let passed = blockEnergies.filter { $0 > absoluteThresholdEnergy }
        guard !passed.isEmpty else { return -.infinity }
        return loudness(meanSquare: mean(passed))
    }

    static func integratedLoudness(blockEnergies: [Double]) -> Double {
        let passed = blockEnergies.filter { $0 > absoluteThresholdEnergy }
        guard !passed.isEmpty else { return -.infinity }
        let relativeThreshold = mean(passed) * integratedRelativeFactor
        let gated = passed.filter { $0 > relativeThreshold }
        guard !gated.isEmpty else { return -.infinity }
        return loudness(meanSquare: mean(gated))
    }

    /// EBU Tech 3342: 95th minus 10th percentile of the gated short-term loudness distribution.
    static func loudnessRange(shortTermEnergies: [Double]) -> Double {
        let sorted = shortTermEnergies.filter { $0 > absoluteThresholdEnergy }.sorted()
        guard !sorted.isEmpty else { return 0 }
        let relativeThreshold = mean(sorted) * rangeRelativeFactor
        let gated = sorted.filter { $0 >= relativeThreshold }
        guard !gated.isEmpty else { return 0 }
        let last = Double(gated.count - 1)
        let high = gated[Int(last * 0.95 + 0.5)]
        let low = gated[Int(last * 0.10 + 0.5)]
        return 10.0 * log10(high) - 10.0 * log10(low)
    }
}
