import Foundation
import Testing
@testable import ShelfCore

@Suite("Matching loudness for an A/B")
struct LoudnessMatchTests {
    /// The point of the feature: the louder mix sounds better almost regardless of what else
    /// changed, so an unmatched A/B really compares output levels.
    @Test func theQuieterSideIsBroughtUpToTheOther() {
        // B is 3 dB quieter, so B gets +3.
        let offsets = LoudnessMatch.offsets(integratedA: -9, integratedB: -12)
        #expect(offsets.sideA == 0)
        #expect(offsets.sideB == 3)
        #expect(offsets.difference == 3)
    }

    @Test func theLouderSideIsBroughtDown() {
        let offsets = LoudnessMatch.offsets(integratedA: -12, integratedB: -9)
        #expect(offsets.sideB == -3)
    }

    @Test func twoEquallyLoudBouncesNeedNoOffset() {
        #expect(LoudnessMatch.offsets(integratedA: -9.4, integratedB: -9.4) == .none)
    }

    /// Analysis runs in the background, so a brand-new bounce may have no number yet. Matching
    /// against a missing value would apply a wrong offset silently.
    @Test func aMissingMeasurementMeansNoMatchRatherThanAGuess() {
        #expect(LoudnessMatch.offsets(integratedA: nil, integratedB: -12) == .none)
        #expect(LoudnessMatch.offsets(integratedA: -9, integratedB: nil) == .none)
        #expect(LoudnessMatch.offsets(integratedA: nil, integratedB: nil) == .none)
    }

    /// A digitally silent file measures −infinity. Applying that faithfully would mute the
    /// comparison or blow the other side up.
    @Test func anInfiniteMeasurementIsNotMatched() {
        #expect(LoudnessMatch.offsets(integratedA: -.infinity, integratedB: -12) == .none)
        #expect(LoudnessMatch.offsets(integratedA: -9, integratedB: .infinity) == .none)
        #expect(LoudnessMatch.offsets(integratedA: .nan, integratedB: -12) == .none)
    }

    @Test func theOffsetIsClampedSoAStrayMeasurementCannotDeafenAnybody() {
        let offsets = LoudnessMatch.offsets(integratedA: -3, integratedB: -60)
        #expect(offsets.sideB == LoudnessMatch.maximumOffsetDB)
        #expect(LoudnessMatch.isBeyondClamp(integratedA: -3, integratedB: -60))
        #expect(!LoudnessMatch.isBeyondClamp(integratedA: -9, integratedB: -12))
    }

    @Test func matchingToAFixedTargetMovesBothSides() {
        let offsets = LoudnessMatch.offsets(
            integratedA: -9, integratedB: -12, reference: .target(lufs: -14))
        #expect(offsets.sideA == -5)
        #expect(offsets.sideB == -2)
    }

    @Test func decibelsConvertToLinearGain() {
        #expect(abs(LoudnessMatch.linearGain(forDB: 0) - 1) < 1e-12)
        #expect(abs(LoudnessMatch.linearGain(forDB: 6) - 1.995_262) < 1e-5)
        #expect(abs(LoudnessMatch.linearGain(forDB: -6) - 0.501_187) < 1e-5)
        // Never hands an audio node a NaN.
        #expect(LoudnessMatch.linearGain(forDB: .nan) == 1)
    }
}

@Suite("Switching sides in an A/B")
struct ABComparisonTests {
    private let pair = ABComparison(bounceA: 1, bounceB: 2, position: 42)

    /// DESIGN.md §7: "switch between two bounces **at the same position**".
    @Test func flippingKeepsThePosition() {
        var subject = pair
        #expect(subject.currentBounce == 1)
        subject.flip()
        #expect(subject.playing == .b)
        #expect(subject.currentBounce == 2)
        #expect(subject.otherBounce == 1)
        #expect(subject.position == 42)
    }

    @Test func flippingTwiceComesBack() {
        var subject = pair
        subject.flip()
        subject.flip()
        #expect(subject == pair)
    }

    /// Two bounces of the same track are rarely the same length, and seeking past the end of the
    /// shorter one would stop playback at the moment of comparison.
    @Test func thePositionIsClampedToTheOtherSidesDuration() {
        #expect(pair.seekPosition(inDuration: 30) == 30)
        #expect(pair.seekPosition(inDuration: 100) == 42)
        #expect(pair.seekPosition(inDuration: nil) == 42)
        #expect(pair.seekPosition(inDuration: 0) == 42)
    }

    @Test func theSidePlayingGetsTheOffsetMeantForIt() {
        var subject = ABComparison(bounceA: 1, bounceB: 2, matchesLoudness: true)
        // B is 6 dB quieter, so B plays at roughly +6 dB and A plays flat.
        #expect(abs(subject.gain(integratedA: -9, integratedB: -15) - 1) < 1e-12)
        subject.flip()
        #expect(abs(subject.gain(integratedA: -9, integratedB: -15) - 1.995_262) < 1e-5)
    }

    @Test func matchingOffAlwaysPlaysFlat() {
        var subject = ABComparison(bounceA: 1, bounceB: 2, matchesLoudness: false)
        #expect(subject.gain(integratedA: -9, integratedB: -15) == 1)
        subject.flip()
        #expect(subject.gain(integratedA: -9, integratedB: -15) == 1)
    }

    @Test func sidesHaveLabelsAndAnOpposite() {
        #expect(ABComparison.Side.a.other == .b)
        #expect(ABComparison.Side.b.other == .a)
        #expect(ABComparison.Side.a.label == "A")
        #expect(ABComparison.Side.b.label == "B")
    }
}
