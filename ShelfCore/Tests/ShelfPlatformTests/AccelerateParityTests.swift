import Foundation
import ShelfCore
import ShelfPlatform
import ShelfTestSupport
import Testing

/// The vectorised kernels against the scalar ones, on the same input.
///
/// The loudness suite pins BS.1770 numbers to tight tolerances, but it only ever runs the default
/// scalar path, so on its own it says nothing about what Accelerate computes. These tests are the
/// guard: the scalar implementation is the oracle, and every vDSP routine has to reproduce it.
///
/// Most of them are exact. `extremes`, `maximumMagnitude` and `widen` do no arithmetic — they pick
/// values or widen them losslessly — so a difference of any size is a bug and the assertions are
/// for equality. `biquad`, `sumOfSquares` and `correlate` add floating-point numbers in a different
/// order than the scalar loop (vDSP uses fused multiply-adds), so those are held to a tolerance
/// measured against the signal's peak; see `expectClose`.
@Suite("Accelerate kernel parity")
struct AccelerateParityTests {
    private let scalar = ScalarAudioKernels()
    private let fast = AccelerateAudioKernels()

    /// Deterministic, wide-ranging material: a tone the filters have real work to do on, plus
    /// noise, plus digital silence and a full-scale sample so the extremes are not all interior.
    private func material(count: Int, seed: UInt64 = 0xA17D) -> [Float] {
        var samples = Signal.noise(sampleRate: Double(count), seconds: 1, seed: seed)
        if samples.count < count { samples += [Float](repeating: 0, count: count - samples.count) }
        samples = Array(samples.prefix(count))
        for i in stride(from: 0, to: count, by: 97) { samples[i] = 0 }
        if count > 3 {
            samples[3] = 1.0
            samples[count - 2] = -1.0
        }
        return samples
    }

    // MARK: - The exact ones

    @Test(arguments: [1, 2, 15, 16, 17, 100, 4_410, 48_000])
    func extremesMatchExactly(count: Int) {
        let input = material(count: count)
        input.withUnsafeBufferPointer { buffer in
            let reference = scalar.extremes(buffer.baseAddress!, count: count)
            let measured = fast.extremes(buffer.baseAddress!, count: count)
            #expect(measured.minimum == reference.minimum, "count \(count)")
            #expect(measured.maximum == reference.maximum, "count \(count)")
        }
    }

    @Test(arguments: [1, 15, 16, 4_410])
    func maximumMagnitudeOfFloatsMatchesExactly(count: Int) {
        let input = material(count: count)
        input.withUnsafeBufferPointer { buffer in
            #expect(
                fast.maximumMagnitude(buffer.baseAddress!, count: count)
                    == scalar.maximumMagnitude(buffer.baseAddress!, count: count))
        }
    }

    @Test(arguments: [1, 15, 16, 4_410])
    func maximumMagnitudeOfDoublesMatchesExactly(count: Int) {
        let input = material(count: count).map(Double.init)
        input.withUnsafeBufferPointer { buffer in
            #expect(
                fast.maximumMagnitude(buffer.baseAddress!, count: count)
                    == scalar.maximumMagnitude(buffer.baseAddress!, count: count))
        }
    }

    @Test func wideningIsLossless() {
        let input = material(count: 1_000)
        var reference = [Double](repeating: .nan, count: input.count)
        var measured = [Double](repeating: .nan, count: input.count)
        input.withUnsafeBufferPointer { source in
            scalar.widen(source.baseAddress!, into: &reference, count: input.count)
            fast.widen(source.baseAddress!, into: &measured, count: input.count)
        }
        #expect(measured == reference)
    }

    /// A zero-length block must be a no-op in both, not a crash and not a stale value: the analyzer
    /// hands an empty trailing chunk to the meters at the end of a file.
    @Test func emptyBlocksAreHandledTheSameWay() {
        var touched = [Double](repeating: 7, count: 4)
        let input = [Double](repeating: 1, count: 4)
        input.withUnsafeBufferPointer { source in
            fast.widen([Float](), into: &touched, count: 0)
            fast.correlate(
                source.baseAddress!, filter: source.baseAddress!, tapCount: 4,
                into: &touched, count: 0)
            #expect(fast.sumOfSquares(source.baseAddress!, count: 0) == 0)
            #expect(fast.maximumMagnitude(source.baseAddress!, count: 0) == 0)
        }
        #expect(touched == [7, 7, 7, 7])
    }

    // MARK: - The ones that re-associate the adds

    /// `vDSP_deq22D` against the scalar recurrence, with the K-weighting coefficients the analyzer
    /// actually uses. Both stages, because the high-pass stage's `b0 = 1, b1 = -2, b2 = 1` is the
    /// case most likely to be special-cased wrong.
    @Test(arguments: [22_050.0, 44_100.0, 48_000.0, 96_000.0])
    func biquadMatchesTheScalarRecurrence(sampleRate: Double) {
        let count = 4_410
        let input = material(count: count)
        var widened = [Double](repeating: 0, count: count + 2)
        input.withUnsafeBufferPointer { source in
            scalar.widen(source.baseAddress!, into: &widened[2], count: count)
        }
        // Non-zero history, so a kernel that quietly ignored the two slots would be caught.
        widened[0] = 0.25
        widened[1] = -0.5

        for coefficients in [Self.shelfTaps(sampleRate), Self.highPassTaps(sampleRate)] {
            var reference = [Double](repeating: 0, count: count + 2)
            var measured = [Double](repeating: 0, count: count + 2)
            reference[0] = -0.125; reference[1] = 0.0625
            measured[0] = -0.125; measured[1] = 0.0625

            widened.withUnsafeBufferPointer { source in
                coefficients.withUnsafeBufferPointer { taps in
                    scalar.biquad(
                        source.baseAddress!, into: &reference,
                        coefficients: taps.baseAddress!, count: count)
                    fast.biquad(
                        source.baseAddress!, into: &measured,
                        coefficients: taps.baseAddress!, count: count)
                }
            }
            expectClose(measured, reference, label: "biquad at \(sampleRate)")
        }
    }

    @Test(arguments: [1, 16, 4_410])
    func sumOfSquaresMatches(count: Int) {
        let input = material(count: count).map(Double.init)
        input.withUnsafeBufferPointer { buffer in
            let reference = scalar.sumOfSquares(buffer.baseAddress!, count: count)
            let measured = fast.sumOfSquares(buffer.baseAddress!, count: count)
            #expect(abs(measured - reference) <= 1e-9 * max(1, abs(reference)), "count \(count)")
        }
    }

    /// The true-peak FIR: each of the four BS.1770 phases, over the same window the meter uses.
    @Test func correlationMatchesForEveryTruePeakPhase() {
        let count = 4_410
        let taps = 12
        let input = material(count: count + taps - 1).map(Double.init)

        for phase in 0..<4 {
            let filter = Array(TruePeakPhases.flat[(phase * taps)..<((phase + 1) * taps)])
            var reference = [Double](repeating: 0, count: count)
            var measured = [Double](repeating: 0, count: count)
            input.withUnsafeBufferPointer { source in
                filter.withUnsafeBufferPointer { f in
                    scalar.correlate(
                        source.baseAddress!, filter: f.baseAddress!, tapCount: taps,
                        into: &reference, count: count)
                    fast.correlate(
                        source.baseAddress!, filter: f.baseAddress!, tapCount: taps,
                        into: &measured, count: count)
                }
            }
            expectClose(measured, reference, label: "phase \(phase)")
        }
    }

    // MARK: - End to end

    /// The real guard: a whole analysis run, scalar against Accelerate, over the same signal and
    /// the same block pattern. Every published metric and every waveform bucket has to agree.
    @Test(arguments: [[512], [1, 7, 4_409], [1_000_000]])
    func everyMetricAgreesOverAFullAnalysis(blockPattern: [Int]) throws {
        let rate = 44_100.0
        let format = AudioFormat(sampleRate: rate, channelCount: 2)
        let left = Signal.sine(frequency: 997, amplitude: 0.5, sampleRate: rate, seconds: 4)
        let right = Signal.noise(sampleRate: rate, seconds: 4, seed: 99)

        let (reference, referencePeaks) = Analysis.run(
            [left, right], format: format, blockPattern: blockPattern,
            expectedFrameCount: left.count, kernels: ScalarAudioKernels())
        let (measured, measuredPeaks) = Analysis.run(
            [left, right], format: format, blockPattern: blockPattern,
            expectedFrameCount: left.count, kernels: AccelerateAudioKernels())

        expectMetricsMatch(measured, reference)
        expectPeaksMatch(measuredPeaks, referencePeaks)
    }

    /// Real audio rather than synthesis, so the comparison covers a signal nobody designed.
    @Test(.enabled(if: ShelfFixtures.vocalStemExists))
    func everyMetricAgreesOnTheFixtureStem() throws {
        let file = try TestWAV.read(contentsOf: ShelfFixtures.vocalStemURL)
        let format = AudioFormat(sampleRate: file.sampleRate, channelCount: file.channels.count)

        let (reference, referencePeaks) = Analysis.run(
            file.channels, format: format, blockPattern: [1_024],
            expectedFrameCount: file.frameCount, kernels: ScalarAudioKernels())
        let (measured, measuredPeaks) = Analysis.run(
            file.channels, format: format, blockPattern: [1_024],
            expectedFrameCount: file.frameCount, kernels: AccelerateAudioKernels())

        expectMetricsMatch(measured, reference)
        expectPeaksMatch(measuredPeaks, referencePeaks)
    }

    /// Digital silence: every metric is an infinity or a zero, and a vectorised path that returned
    /// a tiny non-zero instead would change what the UI shows.
    @Test func silenceAgrees() {
        let format = AudioFormat(sampleRate: 48_000, channelCount: 2)
        let quiet = Signal.silence(sampleRate: 48_000, seconds: 1)

        let (reference, _) = Analysis.run(
            [quiet, quiet], format: format, blockPattern: [480], kernels: ScalarAudioKernels())
        let (measured, _) = Analysis.run(
            [quiet, quiet], format: format, blockPattern: [480], kernels: AccelerateAudioKernels())

        #expect(measured.integratedLUFS == reference.integratedLUFS)
        #expect(measured.truePeakDBTP == reference.truePeakDBTP)
        #expect(measured.samplePeakDBFS == reference.samplePeakDBFS)
    }

    // MARK: - Helpers

    /// Deliberately far tighter than anything the app displays. The measured disagreement between
    /// the two paths is around 1e-15 dB — pure last-bit rounding — so a bar at 1e-9 dB leaves six
    /// orders of magnitude of headroom and still fails on anything structural.
    ///
    /// The looser 0.001 dB that reads as "invisible to the user" would have been too loose to be
    /// worth having: a `biquad` that dropped the two history samples at every sub-block boundary
    /// passes at 0.001 dB and fails here. That bug is invisible to `BlockSizeInvarianceTests` too,
    /// because the analyzer re-chunks to a fixed 100 ms regardless of how the caller split its
    /// blocks, so this is the only end-to-end assertion that would catch it.
    private static let decibelTolerance = 1e-9

    private func expectMetricsMatch(
        _ measured: LoudnessResult,
        _ reference: LoudnessResult,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        func check(_ name: String, _ a: Double, _ b: Double) {
            if a == b { return }
            #expect(
                a.isFinite == b.isFinite && abs(a - b) <= Self.decibelTolerance,
                "\(name): \(a) vs \(b)",
                sourceLocation: sourceLocation)
        }
        check("integratedLUFS", measured.integratedLUFS, reference.integratedLUFS)
        check("shortTermMaxLUFS", measured.shortTermMaxLUFS, reference.shortTermMaxLUFS)
        check("momentaryMaxLUFS", measured.momentaryMaxLUFS, reference.momentaryMaxLUFS)
        check("loudnessRange", measured.loudnessRange, reference.loudnessRange)
        check("truePeakDBTP", measured.truePeakDBTP, reference.truePeakDBTP)
        check("samplePeakDBFS", measured.samplePeakDBFS, reference.samplePeakDBFS)
        check("correlation", measured.correlation, reference.correlation)
        #expect(measured.frameCount == reference.frameCount, sourceLocation: sourceLocation)
        #expect(
            measured.durationSeconds == reference.durationSeconds, sourceLocation: sourceLocation)
    }

    /// Min and max per bucket are picked, never summed, so the waveform must match to the bit. A
    /// reversed or dropped channel shows up here first.
    private func expectPeaksMatch(
        _ measured: WaveformPeaks,
        _ reference: WaveformPeaks,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(measured.channelCount == reference.channelCount, sourceLocation: sourceLocation)
        #expect(measured.framesPerBucket == reference.framesPerBucket, sourceLocation: sourceLocation)
        #expect(measured.bucketCount == reference.bucketCount, sourceLocation: sourceLocation)
        #expect(measured.minimums == reference.minimums, sourceLocation: sourceLocation)
        #expect(measured.maximums == reference.maximums, sourceLocation: sourceLocation)
    }

    /// Worst absolute difference, measured against the *signal's* peak rather than each sample's
    /// own value. Per-sample relative error is the wrong ruler here: vDSP uses fused multiply-adds
    /// and a different association, so a sample that lands near zero through cancellation can show
    /// a relative error of 1e-9 while the absolute difference is 4e-13 — noise, by any standard the
    /// app cares about. A genuine disagreement (wrong coefficient order, dropped history, reversed
    /// taps) is of the order of the signal itself, four to ten orders of magnitude above this bar.
    private func expectClose(
        _ measured: [Double],
        _ reference: [Double],
        label: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(measured.count == reference.count, "\(label)", sourceLocation: sourceLocation)
        var peak = 0.0
        for value in reference { peak = max(peak, abs(value)) }
        guard peak > 0 else {
            #expect(measured == reference, "\(label)", sourceLocation: sourceLocation)
            return
        }

        var worst = 0.0
        var worstIndex = 0
        for i in 0..<min(measured.count, reference.count) {
            let error = abs(measured[i] - reference[i])
            if error > worst { worst = error; worstIndex = i }
        }
        let relativeToPeak = worst / peak
        let detail = """
            \(label): worst difference \(worst) at \(worstIndex) \
            (\(measured[worstIndex]) vs \(reference[worstIndex])), \
            \(relativeToPeak) of the signal peak \(peak)
            """
        #expect(relativeToPeak < 1e-10, "\(detail)", sourceLocation: sourceLocation)
    }

    private static func shelfTaps(_ sampleRate: Double) -> [Double] {
        // Recomputed here from the published analogue prototype rather than reached for inside
        // ShelfCore, so this test depends only on the public API.
        let f0 = 1681.974450955533, gainDB = 3.999843853973347, q = 0.7071752369554196
        let k = tan(.pi * f0 / sampleRate)
        let vh = pow(10.0, gainDB / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        let a0 = 1.0 + k / q + k * k
        return [
            (vh + vb * k / q + k * k) / a0,
            2.0 * (k * k - vh) / a0,
            (vh - vb * k / q + k * k) / a0,
            2.0 * (k * k - 1.0) / a0,
            (1.0 - k / q + k * k) / a0,
        ]
    }

    private static func highPassTaps(_ sampleRate: Double) -> [Double] {
        let f0 = 38.13547087602444, q = 0.5003270373238773
        let k = tan(.pi * f0 / sampleRate)
        let a0 = 1.0 + k / q + k * k
        return [1.0, -2.0, 1.0, 2.0 * (k * k - 1.0) / a0, (1.0 - k / q + k * k) / a0]
    }
}

/// The ITU-R BS.1770-4 Attachment 1 polyphase taps, repeated here so the parity test feeds the
/// correlate kernel the same filter the meter does without reaching into `ShelfCore`'s internals.
private enum TruePeakPhases {
    static let flat: [Double] = [
        0.0017089843750, 0.0109863281250, -0.0196533203125, 0.0332031250000,
        -0.0594482421875, 0.1373291015625, 0.9721679687500, -0.1022949218750,
        0.0476074218750, -0.0266113281250, 0.0148925781250, -0.0083007812500,

        -0.0291748046875, 0.0292968750000, -0.0517578125000, 0.0891113281250,
        -0.1665039062500, 0.4650878906250, 0.7797851562500, -0.2003173828125,
        0.1015625000000, -0.0582275390625, 0.0330810546875, -0.0189208984375,

        -0.0189208984375, 0.0330810546875, -0.0582275390625, 0.1015625000000,
        -0.2003173828125, 0.7797851562500, 0.4650878906250, -0.1665039062500,
        0.0891113281250, -0.0517578125000, 0.0292968750000, -0.0291748046875,

        -0.0083007812500, 0.0148925781250, -0.0266113281250, 0.0476074218750,
        -0.1022949218750, 0.9721679687500, 0.1373291015625, -0.0594482421875,
        0.0332031250000, -0.0196533203125, 0.0109863281250, 0.0017089843750,
    ]
}
