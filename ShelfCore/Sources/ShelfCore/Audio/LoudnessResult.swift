/// Offline analysis of one bounce, per DESIGN.md §7.
///
/// Loudness fields are `-Double.infinity` when nothing passed the gate (digital silence, or a
/// file shorter than one 400 ms block). Callers storing these should write NULL in that case.
public struct LoudnessResult: Sendable, Equatable {
    public let integratedLUFS: Double
    public let shortTermMaxLUFS: Double
    public let momentaryMaxLUFS: Double
    public let loudnessRange: Double
    public let truePeakDBTP: Double
    public let samplePeakDBFS: Double
    /// +1 identical channels, -1 inverted, ~0 uncorrelated. Measured on channels 0 and 1;
    /// 1.0 for mono, 0 when either channel is digitally silent.
    public let correlation: Double
    public let frameCount: Int
    public let durationSeconds: Double

    public init(
        integratedLUFS: Double,
        shortTermMaxLUFS: Double,
        momentaryMaxLUFS: Double,
        loudnessRange: Double,
        truePeakDBTP: Double,
        samplePeakDBFS: Double,
        correlation: Double,
        frameCount: Int,
        durationSeconds: Double
    ) {
        self.integratedLUFS = integratedLUFS
        self.shortTermMaxLUFS = shortTermMaxLUFS
        self.momentaryMaxLUFS = momentaryMaxLUFS
        self.loudnessRange = loudnessRange
        self.truePeakDBTP = truePeakDBTP
        self.samplePeakDBFS = samplePeakDBFS
        self.correlation = correlation
        self.frameCount = frameCount
        self.durationSeconds = durationSeconds
    }
}
