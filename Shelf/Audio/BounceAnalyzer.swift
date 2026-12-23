import AVFoundation
import Foundation
import ShelfCore
import ShelfPlatform

struct BounceAnalysis: Sendable, Equatable {
    var url: URL
    /// Frame count here is what was actually decoded, not what the header claimed.
    var properties: AudioFileProperties
    var loudness: LoudnessResult
    var peaks: WaveformPeaks
}

/// Offline analysis of one bounce: decode here, measure in `ShelfCore`.
///
/// Synchronous and thread-confined on purpose. Each call builds its own `LoudnessAnalyzer`, which
/// is not `Sendable`, and never lets it escape. Use `BounceAnalysisService` to run these off the
/// main actor with bounded concurrency.
enum BounceAnalyzer {
    static func analyze(
        _ url: URL,
        peakBuckets: Int = 2_000,
        blockFrames: AVAudioFrameCount = AudioFileDecoder.defaultBlockFrames
    ) throws -> BounceAnalysis {
        var analyzer: LoudnessAnalyzer?

        let decoded = try AudioFileDecoder.decode(
            url,
            blockFrames: blockFrames,
            onOpen: { declared in
                analyzer = LoudnessAnalyzer(
                    format: declared.format,
                    peakBuckets: peakBuckets,
                    expectedFrameCount: declared.frameCount,
                    kernels: AccelerateAudioKernels()
                )
            },
            onBlock: { channels, frameCount in
                analyzer?.append(channels, frameCount: frameCount)
            }
        )

        guard let analyzer else { throw AudioDecodeError.emptyFile(path: url.path) }
        let (loudness, peaks) = analyzer.finish()
        return BounceAnalysis(url: url, properties: decoded, loudness: loudness, peaks: peaks)
    }
}
