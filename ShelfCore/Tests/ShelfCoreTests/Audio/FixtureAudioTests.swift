import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

/// Real audio from the read-only fixture. `fixtures/README.md` records "No bounces", so the one
/// file long enough for a 3 s short-term window is the unused vocal stem: 24-bit stereo 44.1 kHz.
/// Nothing here writes to the fixture.
@Suite("Real fixture audio", .enabled(if: ShelfFixtures.vocalStemExists))
struct FixtureAudioTests {
    private func stem() throws -> TestWAV.File {
        let url = ShelfFixtures.vocalStemURL
        return try TestWAV.read(contentsOf: url)
    }

    @Test func readsTheStemAsStereo44k() throws {
        let file = try stem()
        #expect(file.sampleRate == 44_100)
        #expect(file.channels.count == 2)
        #expect(file.frameCount > 44_100 * 3)
    }

    @Test func analysesRealAudioPlausibly() throws {
        let file = try stem()
        let format = AudioFormat(sampleRate: file.sampleRate, channelCount: file.channels.count)
        let (result, peaks) = Analysis.run(
            file.channels,
            format: format,
            blockPattern: [8192],
            expectedFrameCount: file.frameCount
        )

        #expect(result.frameCount == file.frameCount)
        #expect(abs(result.durationSeconds - Double(file.frameCount) / 44_100.0) < 1e-9)
        // A vocal stem: quiet, not silent, and nowhere near clipping.
        #expect(result.integratedLUFS > -60)
        #expect(result.integratedLUFS < -6)
        #expect(result.shortTermMaxLUFS >= result.integratedLUFS - 10)
        #expect(result.truePeakDBTP >= result.samplePeakDBFS)
        #expect(result.truePeakDBTP < 0.5)
        #expect(result.loudnessRange >= 0)
        #expect(result.correlation > 0.5)
        // ceil(frames / 2000) frames per bucket, so the last bucket may be short and the count
        // lands just under the target.
        #expect(peaks.bucketCount > 1_900)
        #expect(peaks.bucketCount <= 2_000)
        #expect((peaks.maximums[0].max() ?? 0) > 0)
        #expect((peaks.minimums[0].min() ?? 0) < 0)
    }

    @Test func realAudioGivesTheSameAnswerInAwkwardBlocks() throws {
        let file = try stem()
        let format = AudioFormat(sampleRate: file.sampleRate, channelCount: file.channels.count)
        let reference = Analysis.run(
            file.channels, format: format, blockPattern: [4410], expectedFrameCount: file.frameCount
        )
        for pattern in [[1], [7], [4409], [4411], [1, 2, 3, 5, 7, 11], [1_000_000]] {
            let other = Analysis.run(
                file.channels, format: format, blockPattern: pattern,
                expectedFrameCount: file.frameCount
            )
            #expect(other.0 == reference.0, "pattern \(pattern)")
            #expect(other.1 == reference.1, "pattern \(pattern)")
        }
    }
}
