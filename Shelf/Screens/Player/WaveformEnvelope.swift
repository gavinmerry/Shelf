import Foundation
import ShelfCore

/// Drawing data for one bounce: a single 0…1 magnitude per cached peak bucket, folded across
/// channels and scaled to the file's own peak.
///
/// A reference type on purpose. SwiftUI decides whether to re-render by comparing a view's stored
/// properties, and comparing two `WaveformPeaks` walks ~2,000 floats per channel. Holding the
/// envelope by reference keeps that array out of the diffing path, so a ten-minute bounce costs
/// exactly what a thirty-second one costs — the bucket count is capped by the analyser either way.
final class WaveformEnvelope: Sendable {
    /// Peak magnitude per bucket, 0…1, already normalised.
    let magnitudes: [Float]
    let duration: TimeInterval
    /// The highest sample magnitude before normalising. 0 means digital silence.
    let peakMagnitude: Float

    init(magnitudes: [Float], duration: TimeInterval, peakMagnitude: Float = 1) {
        self.magnitudes = magnitudes
        self.duration = duration
        self.peakMagnitude = peakMagnitude
    }

    convenience init(peaks: WaveformPeaks, duration: TimeInterval) {
        let bucketCount = peaks.bucketCount
        guard bucketCount > 0, peaks.channelCount > 0 else {
            self.init(magnitudes: [], duration: duration, peakMagnitude: 0)
            return
        }

        var folded = [Float](repeating: 0, count: bucketCount)
        for channel in 0..<min(peaks.channelCount, min(peaks.minimums.count, peaks.maximums.count)) {
            let minimums = peaks.minimums[channel]
            let maximums = peaks.maximums[channel]
            for bucket in 0..<min(bucketCount, min(minimums.count, maximums.count)) {
                let magnitude = max(abs(minimums[bucket]), abs(maximums[bucket]))
                if magnitude > folded[bucket] { folded[bucket] = magnitude }
            }
        }

        let peak = folded.max() ?? 0
        // A rough bounce exported ten dB down is still a waveform, so the envelope is scaled to
        // its own peak. Below about −60 dBFS there is nothing to show and scaling only magnifies
        // the noise floor.
        if peak > 0.001 {
            let scale = 1 / peak
            for index in folded.indices {
                folded[index] = min(1, folded[index] * scale)
            }
        }
        self.init(magnitudes: folded, duration: duration, peakMagnitude: peak)
    }

    var isEmpty: Bool { magnitudes.isEmpty }

    /// The loudest magnitude in `[start, end)` of the file — what one drawn bar represents.
    /// Reading straight out of the stored array means the renderer allocates nothing per frame.
    func magnitude(from start: Double, to end: Double) -> Float {
        let count = magnitudes.count
        guard count > 0 else { return 0 }
        var lower = Int(start * Double(count))
        var upper = Int(end * Double(count))
        lower = min(max(0, lower), count - 1)
        upper = min(max(lower + 1, upper), count)

        var peak: Float = 0
        for index in lower..<upper where magnitudes[index] > peak {
            peak = magnitudes[index]
        }
        return peak
    }
}

extension WaveformEnvelope: Equatable {
    /// Identity, not contents: two envelopes built from the same analysis are the same object.
    static func == (lhs: WaveformEnvelope, rhs: WaveformEnvelope) -> Bool { lhs === rhs }
}
