import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

@Suite("Waveform peak buckets")
struct WaveformPeakTests {
    static let rate = 48_000.0
    static let stereo = AudioFormat(sampleRate: rate, channelCount: 2)

    @Test func aRampGivesTheFirstAndLastSampleOfEachBucket() {
        // 1000 frames into 10 buckets: 100 frames each, min at the start and max at the end.
        let ramp = (0..<1000).map { Float($0) / 1000.0 }
        let format = AudioFormat(sampleRate: Self.rate, channelCount: 1)
        let (_, peaks) = Analysis.run(
            [ramp], format: format, blockPattern: [37], peakBuckets: 10, expectedFrameCount: 1000
        )
        #expect(peaks.framesPerBucket == 100)
        #expect(peaks.bucketCount == 10)
        for bucket in 0..<10 {
            #expect(abs(peaks.minimums[0][bucket] - Float(bucket * 100) / 1000.0) < 1e-7)
            #expect(abs(peaks.maximums[0][bucket] - Float(bucket * 100 + 99) / 1000.0) < 1e-7)
        }
    }

    @Test func buckettingIsIndependentOfTheCallersBlockSizes() {
        let ramp = (0..<1000).map { Float($0) / 1000.0 }
        let format = AudioFormat(sampleRate: Self.rate, channelCount: 1)
        let reference = Analysis.run(
            [ramp], format: format, blockPattern: [1000], peakBuckets: 10, expectedFrameCount: 1000
        ).1
        for pattern in [[1], [7], [13], [99], [101], [1, 2, 3, 5, 7, 11]] {
            let other = Analysis.run(
                [ramp], format: format, blockPattern: pattern, peakBuckets: 10, expectedFrameCount: 1000
            ).1
            #expect(other == reference, "pattern \(pattern)")
        }
    }

    @Test func aSineFillsEveryBucketToItsAmplitude() {
        // 2 s at 48 kHz into 2000 buckets is 48 frames per bucket; at 2 kHz that is two whole
        // cycles, so every bucket must see both a crest and a trough.
        let tone = Signal.sine(frequency: 2000, amplitude: 0.75, sampleRate: Self.rate, seconds: 2)
        let (_, peaks) = Analysis.run(
            [tone, tone], format: Self.stereo, blockPattern: [1234], expectedFrameCount: tone.count
        )
        #expect(peaks.channelCount == 2)
        #expect(peaks.bucketCount == 2000)
        #expect(peaks.framesPerBucket == 48)
        var lowestMaximum = Float.infinity
        for channel in 0..<2 {
            for bucket in 0..<peaks.bucketCount {
                lowestMaximum = min(lowestMaximum, peaks.maximums[channel][bucket])
                #expect(peaks.maximums[channel][bucket] > 0.73)
                #expect(peaks.minimums[channel][bucket] < -0.73)
                #expect(peaks.maximums[channel][bucket] <= 0.75)
                #expect(peaks.minimums[channel][bucket] >= -0.75)
            }
        }
        #expect(lowestMaximum > 0.73)
    }

    /// Without a length hint the collector halves its resolution as the file turns out to be
    /// longer than expected, so the bucket count lands between half the target and the target.
    @Test func adaptsWhenTheLengthIsNotKnownUpFront() {
        let tone = Signal.sine(frequency: 440, amplitude: 0.5, sampleRate: Self.rate, seconds: 3)
        let (_, peaks) = Analysis.run([tone, tone], format: Self.stereo, blockPattern: [4096])
        #expect(peaks.bucketCount > 1000)
        #expect(peaks.bucketCount <= 2000)
        #expect(peaks.framesPerBucket * peaks.bucketCount >= tone.count)
        #expect((peaks.framesPerBucket - 1) * peaks.bucketCount < tone.count)
    }

    @Test func theHintOnlyAffectsResolutionNotTheValues() {
        let tone = Signal.sine(frequency: 97, amplitude: 0.5, sampleRate: Self.rate, seconds: 1)
        let format = AudioFormat(sampleRate: Self.rate, channelCount: 1)
        // 48000 frames, 2000 buckets: the hint gives 24 frames per bucket; without it the
        // doubling lands on 32, so compare the overall envelope instead of bucket for bucket.
        let hinted = Analysis.run(
            [tone], format: format, blockPattern: [999], expectedFrameCount: tone.count
        ).1
        let blind = Analysis.run([tone], format: format, blockPattern: [999]).1
        #expect(hinted.framesPerBucket == 24)
        #expect(blind.framesPerBucket == 32)
        let hintedMax = hinted.maximums[0].max() ?? 0
        let blindMax = blind.maximums[0].max() ?? 0
        #expect(abs(hintedMax - blindMax) < 1e-6)
    }

    @Test func aSingleFrameStillProducesABucket() {
        let format = AudioFormat(sampleRate: Self.rate, channelCount: 1)
        let (_, peaks) = Analysis.run([[0.25]], format: format, blockPattern: [1], peakBuckets: 2000)
        #expect(peaks.bucketCount == 1)
        #expect(peaks.minimums[0] == [0.25])
        #expect(peaks.maximums[0] == [0.25])
    }

    @Test func collectorMergesPairsWhenItRunsPastTheTarget() {
        var collector = WaveformPeakCollector(channelCount: 1, targetBuckets: 4, expectedFrameCount: nil)
        let values: [Float] = [0, 1, 2, 3, 4, 5, 6, 7]
        values.withUnsafeBufferPointer { buffer in
            collector.add(buffer.baseAddress!, count: 8, channel: 0, startFrame: 0)
        }
        // Eight frames, four buckets: each bucket is two frames wide after one compaction.
        #expect(collector.framesPerBucket == 2)
        let peaks = collector.finish()
        #expect(peaks.minimums[0] == [0, 2, 4, 6])
        #expect(peaks.maximums[0] == [1, 3, 5, 7])
    }

    @Test func peaksAreIndependentPerChannel() {
        let loud = Signal.sine(frequency: 440, amplitude: 0.9, sampleRate: Self.rate, seconds: 1)
        let quiet = Signal.sine(frequency: 440, amplitude: 0.1, sampleRate: Self.rate, seconds: 1)
        let (_, peaks) = Analysis.run(
            [loud, quiet], format: Self.stereo, blockPattern: [4096], expectedFrameCount: loud.count
        )
        #expect((peaks.maximums[0].max() ?? 0) > 0.89)
        #expect((peaks.maximums[1].max() ?? 0) < 0.11)
    }
}
