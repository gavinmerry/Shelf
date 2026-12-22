import Foundation
import ShelfCore

/// Hands `LibraryIndexer` the decoder it cannot have.
///
/// Reading an audio file needs AVFoundation, which the portable target may not import
/// (DESIGN.md 2), so the indexer measures bounces through `BounceAnalysing` and the app plugs in
/// `BounceAnalysisService`. That service is shared with the player, so a first import and a
/// user pressing play contend for one bounded pool rather than two.
struct LiveBounceAnalyser: BounceAnalysing {
    private let service: BounceAnalysisService

    init(service: BounceAnalysisService = .shared) {
        self.service = service
    }

    func analyse(_ url: URL, peakBuckets: Int) async throws -> AnalysedBounce {
        let analysis = try await service.analyze(url, peakBuckets: peakBuckets)
        return AnalysedBounce(
            duration: analysis.properties.duration,
            sampleRate: analysis.properties.sampleRate,
            loudness: analysis.loudness,
            peaks: analysis.peaks)
    }
}
