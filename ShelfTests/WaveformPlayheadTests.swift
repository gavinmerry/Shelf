import Foundation
import Testing
@testable import Shelf

/// The playhead's position between two position samples (GitHub #4).
///
/// The issue is that the playhead moved in visible steps. One cause was arithmetic: `BouncePlayer`
/// samples `engine.currentTime` at 30Hz, and a playhead drawn only at those samples hops rather
/// than glides. The fix estimates the position in between, which is a trade — an estimate can be
/// wrong — so what is asserted here is the bound on being wrong, not merely that it moves.
@Suite("Waveform playhead extrapolation")
struct WaveformPlayheadTests {
    private let duration: TimeInterval = 200

    /// The point of the whole exercise: two draws in the same 33ms sample window put the playhead
    /// in two different places.
    @Test("Moves between samples")
    func movesBetweenSamples() {
        let early = WaveformPlayhead.extrapolated(from: 0.5, duration: duration, elapsed: 0.008)
        let late = WaveformPlayhead.extrapolated(from: 0.5, duration: duration, elapsed: 0.024)

        #expect(early > 0.5, "A frame after the sample the playhead should have moved")
        #expect(late > early, "A later frame in the same window should be further on")
    }

    /// One second of wall clock is one second of audio — not a tenth, not two. A fraction of the
    /// duration is the unit, so the check is in seconds.
    @Test("Advances at one second per second")
    func advancesInRealTime() {
        let shown = WaveformPlayhead.extrapolated(from: 0.25, duration: duration, elapsed: 0.02)
        let seconds = shown * duration

        #expect(abs(seconds - (0.25 * duration + 0.02)) < 0.0001)
    }

    /// A long file is the case a rate error hides in: the same 20ms is a far smaller *fraction* of
    /// it, and an implementation that advanced by a fixed fraction instead of by time would be
    /// wrong here and nowhere else.
    @Test("Scales with the length of the file", arguments: [30.0, 200.0, 3_600.0])
    func scalesWithDuration(duration: TimeInterval) {
        let shown = WaveformPlayhead.extrapolated(from: 0.5, duration: duration, elapsed: 0.02)

        #expect(abs((shown - 0.5) * duration - 0.02) < 0.0001)
    }

    /// Stop sampling and the playhead must stop too. Without the clamp a stalled engine — or a
    /// `BouncePlayer` that stopped polling without clearing `isPlaying` — would have the playhead
    /// sail off to the end of a file that is not playing.
    @Test("Stops after two missed samples")
    func stopsWhenSamplesStop() {
        let parked = WaveformPlayhead.extrapolated(from: 0.5, duration: duration, elapsed: 30)
        let limit = 0.5 + WaveformPlayhead.maximumExtrapolation / duration

        #expect(abs(parked - limit) < 0.0001, "Half a minute of silence must not move it half a minute")
        #expect(
            parked == WaveformPlayhead.extrapolated(from: 0.5, duration: duration, elapsed: 300),
            "And it must stay parked however long the silence lasts")
    }

    /// 66ms of slack covers an ordinary late sample without covering a stopped clock. Asserted as a
    /// span either side of the limit so the boundary itself is pinned, not just the two extremes.
    @Test("Extrapolates right up to the limit")
    func coversOneLateSample() {
        let justInside = WaveformPlayhead.extrapolated(
            from: 0.5, duration: duration, elapsed: WaveformPlayhead.maximumExtrapolation - 0.001)
        let atLimit = WaveformPlayhead.extrapolated(
            from: 0.5, duration: duration, elapsed: WaveformPlayhead.maximumExtrapolation)
        let past = WaveformPlayhead.extrapolated(
            from: 0.5, duration: duration, elapsed: WaveformPlayhead.maximumExtrapolation + 0.001)

        #expect(justInside < atLimit)
        #expect(atLimit == past)
        #expect(
            WaveformPlayhead.maximumExtrapolation >= WaveformPlayhead.sampleInterval,
            "Less than one sample interval of slack would leave a visible stall every late frame")
    }

    /// The playhead may never go backwards: it is read as "where the music is", and a reversal is
    /// worse than a stall. `elapsed` can be negative if the system clock is adjusted between the
    /// sample and the frame.
    @Test("Never runs backwards", arguments: [-0.02, -5.0, 0.0])
    func neverRunsBackwards(elapsed: TimeInterval) {
        #expect(WaveformPlayhead.extrapolated(from: 0.4, duration: duration, elapsed: elapsed) >= 0.4)
    }

    /// The last 66ms of a file would otherwise estimate past the end, and `progress > 1` draws a
    /// played layer wider than the waveform.
    @Test("Never runs past the end")
    func clampsToTheEnd() {
        #expect(WaveformPlayhead.extrapolated(from: 0.999, duration: 1, elapsed: 0.05) == 1)
        #expect(WaveformPlayhead.extrapolated(from: 1, duration: duration, elapsed: 0.02) == 1)
    }

    /// Before a bounce is measured the duration is zero, and dividing by it would hand the view a
    /// NaN to position a clip rectangle with.
    @Test("Survives an unmeasured bounce")
    func toleratesZeroDuration() {
        let shown = WaveformPlayhead.extrapolated(from: 0.3, duration: 0, elapsed: 0.02)

        #expect(shown == 0.3)
        #expect(!shown.isNaN)
    }
}
