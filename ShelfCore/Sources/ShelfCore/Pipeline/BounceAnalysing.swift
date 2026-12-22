import Foundation

/// One analysed bounce (DESIGN.md 4.9), as `LibraryIndexer` needs it.
public struct AnalysedBounce: Sendable, Equatable {
    /// What was actually decoded, which is not always what the file's header claims.
    public var duration: Double
    public var sampleRate: Double
    public var loudness: LoudnessResult
    public var peaks: WaveformPeaks

    public init(
        duration: Double,
        sampleRate: Double,
        loudness: LoudnessResult,
        peaks: WaveformPeaks
    ) {
        self.duration = duration
        self.sampleRate = sampleRate
        self.loudness = loudness
        self.peaks = peaks
    }
}

/// Offline analysis of one bounce, injected into `LibraryIndexer.Options`.
///
/// Decoding audio needs AVFoundation, which cannot live in the portable target (DESIGN.md 2), so
/// the indexer calls through this seam and the app supplies the decoder. Implementations are
/// called concurrently and must bound their own decoding if that matters to them.
public protocol BounceAnalysing: Sendable {
    func analyse(_ url: URL, peakBuckets: Int) async throws -> AnalysedBounce
}
