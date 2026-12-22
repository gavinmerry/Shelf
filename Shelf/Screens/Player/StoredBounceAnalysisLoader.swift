import Foundation
import ShelfCore

/// Where a bounce's analysis comes from before anything decodes audio.
///
/// Without this the player measured the file again on every press of play. In a Release build
/// that is only a couple of hundred milliseconds, so it showed as a flash of the measuring
/// spinner; in Debug it was twenty seconds. Either way it was work already done and stored.
protocol StoredBounceAnalysisLoading: Sendable {
    /// The stored analysis for this file, or nil when there is none or it no longer matches.
    func analysis(for url: URL) async -> BounceAnalysis?

    /// Keeps what the player just measured, so the next press is instant.
    func save(_ analysis: BounceAnalysis) async
}

struct StoredBounceAnalysisLoader: StoredBounceAnalysisLoading {
    let store: LibraryStore

    func analysis(for url: URL) async -> BounceAnalysis? {
        guard let bounce = try? await store.bounce(path: url.path),
              let bounceID = bounce.id,
              let stored = try? await store.bounceAnalysis(bounceID: bounceID),
              matchesFileOnDisk(bounce, url: url),
              let peaks = try? await store.peaks(forBounceID: bounceID)
        else { return nil }

        return BounceAnalysis(
            url: url,
            properties: AudioFileProperties(
                sampleRate: stored.sampleRate,
                channelCount: max(1, peaks.channelCount),
                frameCount: Int((stored.duration * stored.sampleRate).rounded())),
            loudness: LoudnessResult(
                integratedLUFS: stored.lufsI ?? -.infinity,
                shortTermMaxLUFS: stored.lufsStMax ?? -.infinity,
                // Neither is stored: the readouts show an em dash for a non-finite value, which
                // is honest, where inventing one would not be.
                momentaryMaxLUFS: -.infinity,
                loudnessRange: stored.lra ?? 0,
                truePeakDBTP: stored.truePeak ?? -.infinity,
                samplePeakDBFS: -.infinity,
                correlation: stored.correlation ?? 0,
                frameCount: Int((stored.duration * stored.sampleRate).rounded()),
                durationSeconds: stored.duration),
            peaks: peaks)
    }

    func save(_ analysis: BounceAnalysis) async {
        guard let bounce = try? await store.bounce(path: analysis.url.path),
              let bounceID = bounce.id,
              let hash = try? FileHash.sha256Hex(contentsOf: analysis.url)
        else { return }
        guard let peaksPath = try? store.writePeaks(analysis.peaks, hash: hash) else { return }
        try? await store.saveBounceAnalysis(
            StoredBounceAnalysis(
                hash: hash,
                peaksPath: peaksPath,
                sampleRate: analysis.properties.sampleRate,
                loudness: analysis.loudness),
            bounceID: bounceID)
    }

    /// Size and modification time, the same cheap comparison the indexer makes before hashing.
    /// A re-exported bounce under the same name must measure again rather than show the old one.
    ///
    /// Deliberately `FileManager`, not `url.resourceValues`: a `URL` caches resource values on the
    /// instance, and the player holds one for as long as a bounce is loaded. Re-exporting over the
    /// same name then kept reporting the old size and modification date, so the stale analysis was
    /// served forever. There is a test for exactly this.
    private func matchesFileOnDisk(_ bounce: BounceRecord, url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date
        else { return false }
        return size.int64Value == bounce.size
            && abs(modified.timeIntervalSince1970 - bounce.mtime) < 1
    }
}
