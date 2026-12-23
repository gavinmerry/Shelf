import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

@Suite("Integrated loudness, gating and range")
struct LoudnessAnalyzerTests {
    static let rate = 48_000.0
    static let stereo = AudioFormat(sampleRate: rate, channelCount: 2)
    /// EBU Tech 3341 states its tolerance as ±0.1 LU.
    static let tolerance = 0.1

    private func stereoTone(lufs: Double, seconds: Double) -> [Float] {
        Signal.sine(
            frequency: 997,
            amplitude: Signal.stereoToneAmplitude(forLUFS: lufs),
            sampleRate: Self.rate,
            seconds: seconds
        )
    }

    // MARK: EBU Tech 3341 cases 1 and 2

    @Test(arguments: [-23.0, -33.0])
    func stereoSineReadsItsNominalLevel(level: Double) {
        let tone = stereoTone(lufs: level, seconds: 5)
        let (result, _) = Analysis.run([tone, tone], format: Self.stereo, blockPattern: [4096])

        #expect(abs(result.integratedLUFS - level) < Self.tolerance)
        #expect(abs(result.shortTermMaxLUFS - level) < Self.tolerance)
        #expect(abs(result.momentaryMaxLUFS - level) < Self.tolerance)
        #expect(result.loudnessRange < 0.1)
        #expect(abs(result.durationSeconds - 5.0) < 1e-9)
    }

    /// One channel of a stereo pair is 3.01 LU quieter than both, because loudness sums channels.
    @Test func monoReadsThreeLUBelowTheSameToneInStereo() {
        let tone = stereoTone(lufs: -23, seconds: 5)
        let mono = AudioFormat(sampleRate: Self.rate, channelCount: 1)
        let (result, _) = Analysis.run([tone], format: mono, blockPattern: [4096])
        #expect(abs(result.integratedLUFS - -26.0103) < Self.tolerance)
    }

    // MARK: Gating

    @Test func silenceIsGatedOutInsteadOfSkewingTheResult() {
        let tone = stereoTone(lufs: -23, seconds: 10)
        let signal = tone + Signal.silence(sampleRate: Self.rate, seconds: 10)
        let (result, _) = Analysis.run([signal, signal], format: Self.stereo, blockPattern: [4096])

        // Averaging the silence in would give -26.0; the absolute gate keeps it at -23.
        #expect(abs(result.integratedLUFS - -23.0) < Self.tolerance)
        #expect(result.integratedLUFS > -23.2)
        #expect(abs(result.durationSeconds - 20.0) < 1e-9)
        // The tone is still the loudest 3 s anywhere in the file.
        #expect(abs(result.shortTermMaxLUFS - -23.0) < Self.tolerance)
    }

    @Test func relativeGateDropsASectionTenLUBelowTheMean() {
        let loud = stereoTone(lufs: -23, seconds: 10)
        let quiet = stereoTone(lufs: -50, seconds: 10)
        let signal = loud + quiet
        let (result, _) = Analysis.run([signal, signal], format: Self.stereo, blockPattern: [4096])

        // -50 passes the -70 absolute gate, so the ungated mean is pulled down to -26.0; the
        // relative gate (ungated mean - 10 LU = -36) then removes it again.
        #expect(abs(result.integratedLUFS - -23.0) < Self.tolerance)
        #expect(abs(result.integratedLUFS - -23.0655) < 0.02)
        #expect(result.integratedLUFS - -26.0016 > 2.8)
    }

    @Test func everythingBelowSeventyLUFSGatesOutCompletely() {
        let whisper = stereoTone(lufs: -90, seconds: 5)
        let (result, _) = Analysis.run([whisper, whisper], format: Self.stereo, blockPattern: [4096])
        #expect(result.integratedLUFS == -.infinity)
        #expect(result.loudnessRange == 0)
        // The signal is still there, just far below the gate.
        #expect(abs(result.samplePeakDBFS - -90.0) < 0.1)
    }

    @Test func digitalSilenceProducesNoLoudnessAtAll() {
        let quiet = Signal.silence(sampleRate: Self.rate, seconds: 2)
        let (result, peaks) = Analysis.run([quiet, quiet], format: Self.stereo, blockPattern: [1000])
        #expect(result.integratedLUFS == -.infinity)
        #expect(result.shortTermMaxLUFS == -.infinity)
        #expect(result.truePeakDBTP == -.infinity)
        #expect(result.samplePeakDBFS == -.infinity)
        #expect(result.correlation == 0)
        #expect(peaks.bucketCount > 0)
    }

    @Test func aFileShorterThanOneGatingBlockHasNoIntegratedLoudness() {
        let tone = stereoTone(lufs: -23, seconds: 0.3)
        let (result, peaks) = Analysis.run([tone, tone], format: Self.stereo, blockPattern: [512])
        #expect(result.integratedLUFS == -.infinity)
        #expect(result.frameCount == 14_400)
        // Peaks and true peak are still measured from the partial tail.
        #expect(abs(result.samplePeakDBFS - -23.0) < 0.1)
        #expect(peaks.bucketCount > 0)
    }

    // MARK: EBU Tech 3342 loudness range

    @Test(arguments: [(-30.0, 10.0), (-15.0, 5.0)])
    func loudnessRangeMatchesTech3342(secondLevel: Double, expectedLRA: Double) {
        let first = stereoTone(lufs: -20, seconds: 10)
        let second = stereoTone(lufs: secondLevel, seconds: 10)
        let signal = first + second
        let (result, _) = Analysis.run([signal, signal], format: Self.stereo, blockPattern: [4096])
        // Tech 3342 quotes ±1 LU for these cases.
        #expect(abs(result.loudnessRange - expectedLRA) < 1.0)
        #expect(abs(result.shortTermMaxLUFS - max(-20.0, secondLevel)) < Self.tolerance)
    }

    @Test func constantLevelHasNoLoudnessRange() {
        let tone = stereoTone(lufs: -20, seconds: 20)
        let (result, _) = Analysis.run([tone, tone], format: Self.stereo, blockPattern: [4096])
        #expect(result.loudnessRange < 0.1)
    }

    // MARK: Live metering

    @Test func liveMetersTrackTheTailOfTheStream() {
        let analyzer = LoudnessAnalyzer(format: Self.stereo)
        let tone = stereoTone(lufs: -23, seconds: 4)
        Analysis.feed(analyzer, [tone, tone], blockPattern: [4096])
        #expect(abs(analyzer.momentaryLUFS - -23.0) < Self.tolerance)
        #expect(abs(analyzer.shortTermLUFS - -23.0) < Self.tolerance)
        #expect(abs(analyzer.currentCorrelation - 1.0) < 1e-9)
        _ = analyzer.finish()
    }

    @Test func momentaryIsUndefinedBeforeTheFirst400Milliseconds() {
        let analyzer = LoudnessAnalyzer(format: Self.stereo)
        let tone = stereoTone(lufs: -23, seconds: 0.25)
        Analysis.feed(analyzer, [tone, tone], blockPattern: [4096])
        #expect(analyzer.momentaryLUFS == -.infinity)
        #expect(analyzer.shortTermLUFS == -.infinity)
        _ = analyzer.finish()
    }

    // MARK: Channel weighting

    @Test func surroundChannelsCarryTheHigherWeight() {
        #expect(ChannelRole.standard.loudnessWeight == 1.0)
        #expect(ChannelRole.surround.loudnessWeight == 1.41)
        #expect(ChannelRole.lfe.loudnessWeight == 0.0)
        #expect(AudioFormat.defaultRoles(channelCount: 2) == [.standard, .standard])
        #expect(AudioFormat.defaultRoles(channelCount: 6)
            == [.standard, .standard, .standard, .lfe, .surround, .surround])
    }

    @Test func lfeIsExcludedFromTheMeasurement() {
        let tone = stereoTone(lufs: -23, seconds: 2)
        let silent = Signal.silence(sampleRate: Self.rate, seconds: 2)
        let format = AudioFormat(sampleRate: Self.rate, channelCount: 6)
        let withLFE = Analysis.run(
            [tone, tone, silent, tone, silent, silent],
            format: format,
            blockPattern: [4096]
        ).0
        let withoutLFE = Analysis.run(
            [tone, tone, silent, silent, silent, silent],
            format: format,
            blockPattern: [4096]
        ).0
        #expect(abs(withLFE.integratedLUFS - withoutLFE.integratedLUFS) < 1e-9)
        #expect(abs(withLFE.integratedLUFS - -23.0) < Self.tolerance)
    }

    @Test func surroundWeightRaisesTheReading() {
        let tone = stereoTone(lufs: -23, seconds: 2)
        let silent = Signal.silence(sampleRate: Self.rate, seconds: 2)
        let format = AudioFormat(sampleRate: Self.rate, channelCount: 5)
        let front = Analysis.run([tone, silent, silent, silent, silent], format: format, blockPattern: [4096]).0
        let surround = Analysis.run([silent, silent, silent, tone, silent], format: format, blockPattern: [4096]).0
        // 10*log10(1.41) = 1.4922 LU.
        #expect(abs((surround.integratedLUFS - front.integratedLUFS) - 1.4922) < 0.01)
    }
}
