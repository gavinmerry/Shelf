import Foundation
import ShelfCore

/// Synthetic material for the player previews.
///
/// The test fixture has no bounces (fixtures/README.md) and the repo's one audio file is a 3.4 s
/// read-only stem, so the previews draw a generated waveform and invented measurements. None of
/// this is ever shown in the app: the views only receive it from a `#Preview`.
enum PlayerPreviewData {
    static let duration: TimeInterval = 372
    static let sampleRate: Double = 48_000

    static let bounceURL = URL(fileURLWithPath: "/private/tmp/Shelf Previews/mix v4.wav")
    static let pendingBounceURL = URL(fileURLWithPath: "/private/tmp/Shelf Previews/mix v3.wav")
    static let roughBounceURL = URL(fileURLWithPath: "/private/tmp/Shelf Previews/rough v1.wav")

    static let items: [BouncePanelItem] = [
        BouncePanelItem(url: bounceURL, title: "mix v4", detail: "today"),
        BouncePanelItem(url: pendingBounceURL, title: "mix v3", detail: "8 Nov"),
        BouncePanelItem(url: roughBounceURL, title: "rough v1", detail: "16 Oct"),
    ]

    static func levels(left: Double, right: Double) -> MeterSnapshot {
        MeterSnapshot(
            leftPeakDBFS: left,
            rightPeakDBFS: right,
            momentaryLUFS: -8.6,
            shortTermLUFS: -8.1,
            correlation: 0.42,
            isLive: true)
    }

    static func loudness(duration: TimeInterval = PlayerPreviewData.duration) -> LoudnessResult {
        LoudnessResult(
            integratedLUFS: -9.8,
            shortTermMaxLUFS: -8.1,
            momentaryMaxLUFS: -7.4,
            loudnessRange: 5.2,
            truePeakDBTP: -0.6,
            samplePeakDBFS: -0.8,
            correlation: 0.42,
            frameCount: Int(duration * sampleRate),
            durationSeconds: duration)
    }

    static func peaks(buckets: Int = 1_200, duration: TimeInterval = PlayerPreviewData.duration) -> WaveformPeaks {
        let left = shape(buckets: buckets, seed: 0x5EED_1234)
        let right = shape(buckets: buckets, seed: 0x1234_5EED)
        return WaveformPeaks(
            channelCount: 2,
            framesPerBucket: max(1, Int(duration * sampleRate) / buckets),
            minimums: [left.map { -$0 }, right.map { -$0 }],
            maximums: [left, right])
    }

    static func envelope(duration: TimeInterval = PlayerPreviewData.duration) -> WaveformEnvelope {
        WaveformEnvelope(peaks: peaks(duration: duration), duration: duration)
    }

    static func analysis(
        url: URL = bounceURL,
        duration: TimeInterval = PlayerPreviewData.duration
    ) -> BounceAnalysis {
        BounceAnalysis(
            url: url,
            properties: AudioFileProperties(
                sampleRate: sampleRate,
                channelCount: 2,
                frameCount: Int(duration * sampleRate)),
            loudness: loudness(duration: duration),
            peaks: peaks(duration: duration))
    }

    static func analyzed(url: URL = bounceURL) -> AnalyzedBounce {
        AnalyzedBounce(analysis: analysis(url: url))
    }

    /// A store that never touches the disk: `mix v4` measured, `mix v3` still being measured.
    @MainActor
    static func store() -> BounceAnalysisStore {
        let store = BounceAnalysisStore(runsAnalysis: false)
        store.insert(analysis())
        store.setState(.analysing, for: pendingBounceURL)
        return store
    }

    /// A plausible arrangement: quiet intro, a breakdown, a long loud section, a softer outro,
    /// with a four-to-the-floor pulse on top.
    private static func shape(buckets: Int, seed: UInt64) -> [Float] {
        var state = seed
        func random() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float((state >> 33) & 0xFFFF) / Float(0xFFFF)
        }

        return (0..<buckets).map { index in
            let position = Float(index) / Float(buckets)
            let section: Float
            switch position {
            case ..<0.07: section = 0.28
            case ..<0.3: section = 0.62
            case ..<0.4: section = 0.34
            case ..<0.82: section = 1.0
            default: section = 0.44
            }
            let pulse = pow(abs(sin(position * .pi * 186)), 6)
            return min(0.97, section * (0.42 + 0.42 * pulse + 0.16 * random()))
        }
    }
}
