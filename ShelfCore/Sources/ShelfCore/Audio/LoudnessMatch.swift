import Foundation

/// Comparing two bounces at the same position (DESIGN.md §7).
///
/// > **A/B:** switch between two bounces at the same position. **Match loudness** applies a gain
/// > offset from the difference in integrated LUFS.
///
/// The whole point is that an A/B is otherwise dishonest: the louder of two mixes sounds better
/// almost regardless of what else changed, so without matching, every comparison is really a
/// comparison of output levels.
public enum LoudnessMatch {
    /// The reference the pair is matched to.
    public enum Reference: Sendable, Equatable {
        /// Match the other side to side A. The usual choice: A is what you had.
        case sideA
        /// Match both to a fixed target, e.g. Settings' −14 LUFS reference.
        case target(lufs: Double)
    }

    /// How much louder or quieter each side has to be made, in dB.
    public struct Offsets: Sendable, Equatable {
        public var sideA: Double
        public var sideB: Double

        /// The adjustment actually applied when switching from A to B, which is what the UI
        /// shows: positive means B had to be turned up.
        public var difference: Double { sideB - sideA }

        public init(sideA: Double, sideB: Double) {
            self.sideA = sideA
            self.sideB = sideB
        }

        public static let none = Offsets(sideA: 0, sideB: 0)
    }

    /// The most a match may move a side, in dB.
    ///
    /// A clamp rather than an unbounded offset because the inputs are not always trustworthy: a
    /// near-silent bounce, or one whose analysis never finished, can produce an integrated value
    /// tens of dB away from the other side, and applying that faithfully would either blow the
    /// user's ears off or make the comparison silent. 12 dB is wide enough for any pair of mixes
    /// of the same track and narrow enough to be survivable.
    public static let maximumOffsetDB = 12.0

    /// The gain offsets that make two bounces equally loud.
    ///
    /// Returns `.none` when either side has no integrated measurement — the analysis runs in the
    /// background and may not have reached a new bounce yet. Matching against a missing number
    /// would silently apply a wrong offset, and no match at all is the honest answer.
    public static func offsets(
        integratedA: Double?,
        integratedB: Double?,
        reference: Reference = .sideA
    ) -> Offsets {
        guard let a = integratedA, let b = integratedB,
              a.isFinite, b.isFinite
        else { return .none }

        switch reference {
        case .sideA:
            return Offsets(sideA: 0, sideB: clamp(a - b))
        case .target(let lufs):
            return Offsets(sideA: clamp(lufs - a), sideB: clamp(lufs - b))
        }
    }

    /// True when the pair is too far apart for the clamp to match them honestly, so the UI can say
    /// so rather than quietly applying a smaller offset than it claims.
    public static func isBeyondClamp(integratedA: Double?, integratedB: Double?) -> Bool {
        guard let a = integratedA, let b = integratedB, a.isFinite, b.isFinite else { return false }
        return abs(a - b) > maximumOffsetDB
    }

    /// A dB offset as a linear gain, which is what an audio node takes.
    public static func linearGain(forDB decibels: Double) -> Double {
        guard decibels.isFinite else { return 1 }
        return pow(10, decibels / 20)
    }

    private static func clamp(_ decibels: Double) -> Double {
        min(max(decibels, -maximumOffsetDB), maximumOffsetDB)
    }
}

/// Which side of an A/B is playing, and where.
///
/// DESIGN.md §7: "switch between two bounces **at the same position**". The position is held by
/// the comparison rather than by either player, so flipping sides is a seek on the new side to
/// where the old one had got to — that is the whole feature, and the reason this is a type at all.
public struct ABComparison: Sendable, Equatable {
    public enum Side: Sendable, Equatable, CaseIterable {
        case a
        case b

        public var other: Side { self == .a ? .b : .a }
        public var label: String { self == .a ? "A" : "B" }
    }

    public var bounceA: Int64
    public var bounceB: Int64
    public var playing: Side
    /// Seconds from the start, shared by both sides.
    public var position: Double
    public var matchesLoudness: Bool

    public init(
        bounceA: Int64,
        bounceB: Int64,
        playing: Side = .a,
        position: Double = 0,
        matchesLoudness: Bool = true
    ) {
        self.bounceA = bounceA
        self.bounceB = bounceB
        self.playing = playing
        self.position = position
        self.matchesLoudness = matchesLoudness
    }

    public var currentBounce: Int64 { playing == .a ? bounceA : bounceB }
    public var otherBounce: Int64 { playing == .a ? bounceB : bounceA }

    /// Flips sides, keeping the position.
    public mutating func flip() {
        playing = playing.other
    }

    /// The gain to apply to whichever side is playing, given both sides' integrated loudness.
    ///
    /// Returns 1 when matching is off, so the caller never has to special-case it.
    public func gain(integratedA: Double?, integratedB: Double?) -> Double {
        guard matchesLoudness else { return 1 }
        let offsets = LoudnessMatch.offsets(integratedA: integratedA, integratedB: integratedB)
        return LoudnessMatch.linearGain(
            forDB: playing == .a ? offsets.sideA : offsets.sideB)
    }

    /// Where to seek the other side to when switching. Clamped to its duration, because two
    /// bounces of the same track are rarely the same length.
    public func seekPosition(inDuration duration: Double?) -> Double {
        guard let duration, duration > 0 else { return max(0, position) }
        return min(max(0, position), duration)
    }
}
