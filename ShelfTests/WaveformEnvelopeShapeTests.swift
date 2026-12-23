import AVFoundation
import Foundation
import Testing
@testable import Shelf

/// Whether the waveform is drawn from the *right* numbers, not merely that numbers exist.
///
/// `WaveformPeakTests`, `WaveformPeaksFileTests` and `BlockSizeInvarianceTests` all cover the
/// arrays `WaveformPeaks` produces. What was untested is everything after that: `WaveformEnvelope`
/// folding peaks into bar magnitudes, which is what the view actually draws. The UI tests assert a
/// waveform *exists* — `app.descendants(matching: .any)["Waveform"]` — and a view that rendered
/// every bar at the same height, upside down, or with a channel dropped would satisfy all of them
/// (GitHub #11).
///
/// So the signal here has a deliberate shape — silence, a burst, then a long decay — and the
/// assertions follow it. Two mistakes the arrangement is specifically built to catch:
///
/// - **Reversed bucket order.** The signal is front-to-back asymmetric: silent at the start, loud
///   just after. Reverse the buckets and the quiet-start assertions fail.
/// - **A dropped channel.** The right channel is silent *except* for one late burst the left
///   channel has decayed well below. Fold only the left and that burst disappears.
///
/// Both were verified by breaking them on purpose — reversing `folded` and skipping channel 1 in
/// `WaveformEnvelope.init(peaks:duration:)` — and checking this suite failed each time.
@Suite("Waveform envelope shape")
struct WaveformEnvelopeShapeTests {
    // The signal, in seconds. Anything reading these as positions divides by `duration`, because
    // `WaveformEnvelope.magnitude(from:to:)` works in 0…1 of the file.
    private static let duration = 4.0
    private static let burstStart = 1.0
    private static let burstEnd = 1.5
    /// The right channel's lone burst, late enough that the left channel has decayed far below it.
    private static let lateBurstStart = 3.5
    private static let lateBurstEnd = 3.6

    private static let sampleRate = 44_100.0
    private static let burstAmplitude: Float = 0.9
    private static let lateBurstAmplitude: Float = 0.5
    /// Chosen so the decay is still clearly above zero at the end of the file rather than down in
    /// the noise floor, where bucketing makes "monotonic" a coin toss.
    private static let decayRate = 1.2

    /// Silence, a burst, then an exponential decay — in the left channel only. The right channel is
    /// silent apart from one late burst, which is how a dropped channel is caught.
    private func writeShapedSignal(to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(Self.sampleRate * Self.duration)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames

        let left = buffer.floatChannelData![0]
        let right = buffer.floatChannelData![1]

        for frame in 0..<Int(frames) {
            let seconds = Double(frame) / Self.sampleRate
            // A tone rather than a constant, so the peak picking has both signs to deal with.
            let tone = Float(sin(2 * .pi * 220 * seconds))

            if seconds < Self.burstStart {
                left[frame] = 0
            } else if seconds < Self.burstEnd {
                left[frame] = tone * Self.burstAmplitude
            } else {
                let decayed = exp(-Self.decayRate * (seconds - Self.burstEnd))
                left[frame] = tone * Self.burstAmplitude * Float(decayed)
            }

            let inLateBurst = seconds >= Self.lateBurstStart && seconds < Self.lateBurstEnd
            right[frame] = inLateBurst ? tone * Self.lateBurstAmplitude : 0
        }

        try file.write(from: buffer)
    }

    private func makeEnvelope() throws -> (envelope: WaveformEnvelope, cleanUp: () -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("envelope-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("shaped.caf")
        try writeShapedSignal(to: url)

        let analysis = try BounceAnalyzer.analyze(url, peakBuckets: 2_000)
        let envelope = WaveformEnvelope(
            peaks: analysis.peaks, duration: analysis.properties.duration)
        return (envelope, { try? FileManager.default.removeItem(at: directory) })
    }

    /// `magnitude(from:to:)` takes fractions of the file, not seconds.
    private func magnitude(
        _ envelope: WaveformEnvelope, from start: Double, to end: Double
    ) -> Float {
        envelope.magnitude(from: start / Self.duration, to: end / Self.duration)
    }

    @Test("The envelope is silent where the signal is", .timeLimit(.minutes(1)))
    func silenceReadsAsSilence() throws {
        let (envelope, cleanUp) = try makeEnvelope()
        defer { cleanUp() }

        #expect(envelope.isEmpty == false)
        // Stopping short of the burst: the last bucket before it straddles the boundary.
        let quiet = magnitude(envelope, from: 0, to: Self.burstStart - 0.05)
        #expect(quiet < 0.02, "A digitally silent second should draw as nothing, got \(quiet)")
    }

    @Test("The burst is the peak, and sets the scale", .timeLimit(.minutes(1)))
    func theBurstIsThePeak() throws {
        let (envelope, cleanUp) = try makeEnvelope()
        defer { cleanUp() }

        let burst = magnitude(envelope, from: Self.burstStart + 0.05, to: Self.burstEnd - 0.05)
        // The envelope normalises to the file's own peak, which this burst is.
        #expect(burst > 0.95, "The loudest region should draw at full height, got \(burst)")
        #expect(
            abs(envelope.peakMagnitude - Self.burstAmplitude) < 0.02,
            "peakMagnitude should report the pre-normalisation peak, got \(envelope.peakMagnitude)")
    }

    /// The assertion that a flat or inverted render cannot satisfy.
    @Test("The decay falls away, bucket after bucket", .timeLimit(.minutes(1)))
    func theDecayIsMonotonic() throws {
        let (envelope, cleanUp) = try makeEnvelope()
        defer { cleanUp() }

        // Sampled in tenths, stopping before the right channel's late burst lifts the fold again.
        let samples = stride(from: Self.burstEnd + 0.1, to: Self.lateBurstStart - 0.1, by: 0.2)
            .map { start in (start, magnitude(envelope, from: start, to: start + 0.1)) }

        #expect(samples.count > 5, "Too few samples to call anything a trend")
        for (earlier, later) in zip(samples, samples.dropFirst()) {
            // Each window takes the loudest bucket in it, so a decaying signal must be
            // non-increasing. The tolerance is for bucket-boundary rounding only.
            #expect(
                later.1 <= earlier.1 + 0.01,
                "The decay rose from \(earlier.1) at \(earlier.0)s to \(later.1) at \(later.0)s")
        }
        #expect(
            samples.last!.1 < samples.first!.1 * 0.5,
            "Over nearly two seconds the decay should at least halve")
    }

    /// Catches a fold that reads only channel 0.
    @Test("A burst in one channel alone still reaches the envelope", .timeLimit(.minutes(1)))
    func neitherChannelIsDropped() throws {
        let (envelope, cleanUp) = try makeEnvelope()
        defer { cleanUp() }

        let lateBurst = magnitude(
            envelope, from: Self.lateBurstStart + 0.01, to: Self.lateBurstEnd - 0.01)
        // The left channel has decayed to roughly a tenth by here, so anything near the right
        // channel's own level can only have come from the right channel.
        let expected = Self.lateBurstAmplitude / Self.burstAmplitude
        #expect(
            lateBurst > expected * 0.8,
            "The right channel's late burst should survive the fold, got \(lateBurst)")

        // And the left channel's decay just before it is well below, so this is a real difference
        // rather than both channels being loud everywhere.
        let justBefore = magnitude(
            envelope, from: Self.lateBurstStart - 0.2, to: Self.lateBurstStart - 0.05)
        #expect(
            justBefore < lateBurst * 0.5,
            "The late burst should stand out against the decay, got \(justBefore)")
    }

    /// Catches buckets written back to front.
    @Test("The envelope is not reversed", .timeLimit(.minutes(1)))
    func theEnvelopeRunsForwards() throws {
        let (envelope, cleanUp) = try makeEnvelope()
        defer { cleanUp() }

        let firstHalfSecond = magnitude(envelope, from: 0, to: 0.5)
        let aroundTheBurst = magnitude(envelope, from: Self.burstStart + 0.05, to: Self.burstEnd)
        let lastHalfSecond = magnitude(envelope, from: Self.duration - 0.5, to: Self.duration)

        #expect(
            firstHalfSecond < aroundTheBurst,
            "The file starts silent and gets loud; reversed, it would not")
        #expect(
            firstHalfSecond < lastHalfSecond,
            "The end of the file carries the right channel's burst; the start carries nothing")
    }
}
