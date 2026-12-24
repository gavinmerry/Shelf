import Foundation

/// A region of a bounce the transport stays inside while looping (DESIGN.md §3.2, GitHub #9).
///
/// The point of it is comparing one section of two mixes: pick eight bars, leave loop on, and
/// switch bounces under it. So a region is held in **seconds, not fractions** — the same eight bars
/// are the same seconds in every bounce of a project, while the same fraction of a longer bounce is
/// somewhere else entirely.
///
/// Validity is the initialiser's job rather than the caller's. A region comes from a drag, and a
/// drag can be backwards, can start or end outside the waveform, and can be a click that moved two
/// pixels — none of which should reach the engine.
public struct LoopRegion: Sendable, Hashable {
    /// Below this a drag was a mis-click, not a loop.
    ///
    /// Generous enough to be unmistakably deliberate and short enough to still be musical: a
    /// sixteenth at 240bpm is 62ms, so a quarter of a second is well under anything anyone would
    /// select on purpose. It also keeps the loop longer than the output buffer, so restarting at
    /// the end is a reschedule rather than a thrash.
    public static let minimumSeconds: TimeInterval = 0.25

    public let start: TimeInterval
    public let end: TimeInterval

    public var duration: TimeInterval { end - start }

    /// Both ends of a drag, in either order, clamped into a file of `duration` seconds.
    ///
    /// Fails rather than correcting when what is left is too short to loop: a region that quietly
    /// grew itself to a quarter of a second would put the loop somewhere the user did not drag.
    public init?(from: TimeInterval, to: TimeInterval, duration: TimeInterval) {
        guard duration > 0 else { return nil }
        let lower = min(max(0, min(from, to)), duration)
        let upper = min(max(0, max(from, to)), duration)
        guard upper - lower >= LoopRegion.minimumSeconds else { return nil }
        self.start = lower
        self.end = upper
    }

    /// A region already known to be sound — from a stored value, or a test.
    public init?(start: TimeInterval, end: TimeInterval) {
        self.init(from: start, to: end, duration: .greatestFiniteMagnitude)
    }

    /// Whether the playhead is inside, treating the end as outside: a playhead *at* the end has
    /// finished the region and belongs back at the start.
    public func contains(_ seconds: TimeInterval) -> Bool {
        seconds >= start && seconds < end
    }

    /// Where playback should carry on from, given where the playhead is.
    ///
    /// Inside the region it stays put — pressing play after selecting a region around the current
    /// position should not jump. Outside it, playback goes to the start of the region rather than
    /// to the nearer edge: the end is where a pass *finishes*, so resuming there would play nothing.
    public func resumePoint(from seconds: TimeInterval) -> TimeInterval {
        contains(seconds) ? seconds : start
    }

    /// The region as fractions of a file of `duration` seconds, for drawing it over a waveform.
    /// Nil when it does not overlap the file at all, which is what a region kept across a switch to
    /// a shorter bounce looks like.
    public func fractions(ofDuration duration: TimeInterval) -> ClosedRange<Double>? {
        guard duration > 0, start < duration else { return nil }
        let lower = min(1, max(0, start / duration))
        let upper = min(1, max(0, end / duration))
        guard upper > lower else { return nil }
        return lower...upper
    }
}
