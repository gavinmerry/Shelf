import Foundation
import Testing
@testable import ShelfCore

/// The loop region a drag on the waveform turns into (GitHub #9).
///
/// All of the interesting behaviour is in rejecting input rather than in accepting it: a drag can
/// be backwards, can leave the waveform, and can be a click that moved. The engine must never be
/// handed any of those.
@Suite("Loop region")
struct LoopRegionTests {
    private let duration: TimeInterval = 360

    @Test("Takes a forward drag as it is")
    func acceptsAForwardDrag() throws {
        let region = try #require(LoopRegion(from: 30, to: 54, duration: duration))

        #expect(region.start == 30)
        #expect(region.end == 54)
        #expect(region.duration == 24)
    }

    /// Dragging right-to-left is as natural as left-to-right and means the same region. Without
    /// this the engine would get `start > end` and schedule a negative number of frames.
    @Test("Takes a backward drag the same way")
    func normalisesABackwardDrag() throws {
        let backward = try #require(LoopRegion(from: 54, to: 30, duration: duration))

        #expect(backward == LoopRegion(from: 30, to: 54, duration: duration))
        #expect(backward.start < backward.end)
    }

    /// A drag that runs off the end of the waveform — easy to do, the pointer leaves the view —
    /// must land inside the file, or the engine schedules past the last frame.
    @Test("Clamps a drag that leaves the waveform")
    func clampsToTheFile() throws {
        let region = try #require(LoopRegion(from: -40, to: duration + 90, duration: duration))

        #expect(region.start == 0)
        #expect(region.end == duration)
    }

    /// A click is a drag of zero length. It must not become a zero-length loop, which would
    /// restart playback every buffer.
    @Test("Refuses a click", arguments: [0.0, 0.05, LoopRegion.minimumSeconds - 0.001])
    func refusesTooShortADrag(travel: TimeInterval) {
        #expect(LoopRegion(from: 100, to: 100 + travel, duration: duration) == nil)
    }

    @Test("Accepts the shortest allowed drag")
    func acceptsTheMinimum() throws {
        let region = try #require(
            LoopRegion(from: 100, to: 100 + LoopRegion.minimumSeconds, duration: duration))

        #expect(region.duration == LoopRegion.minimumSeconds)
    }

    /// Clamping happens before the length check, so a drag that is long only because it ran off
    /// the end is judged on what is left of it inside the file.
    @Test("Judges the length after clamping, not before")
    func clampsBeforeCheckingTheLength() {
        // Twenty seconds of drag, all but a hundredth of a second of it past the end of the file.
        #expect(LoopRegion(from: duration - 0.01, to: duration + 20, duration: duration) == nil)
    }

    /// Nothing can be selected in a bounce that has not been measured yet.
    @Test("Refuses an unmeasured bounce")
    func refusesZeroDuration() {
        #expect(LoopRegion(from: 0, to: 10, duration: 0) == nil)
    }

    @Test("Treats the end as outside")
    func endIsOutside() throws {
        let region = try #require(LoopRegion(from: 30, to: 54, duration: duration))

        #expect(region.contains(30))
        #expect(region.contains(53.999))
        #expect(!region.contains(54), "A playhead at the end has finished the pass")
        #expect(!region.contains(29.999))
    }

    /// Pressing play with the playhead already inside the region should not move it. Selecting a
    /// region around where you are and pressing play is the common case, and jumping to the start
    /// of it would lose the spot.
    @Test("Resumes where it is when that is inside")
    func resumesInPlace() throws {
        let region = try #require(LoopRegion(from: 30, to: 54, duration: duration))

        #expect(region.resumePoint(from: 42) == 42)
    }

    /// And from the start — never the nearer edge — when it is outside. The end is where a pass
    /// finishes, so resuming there would play nothing and immediately loop.
    @Test("Resumes from the start when outside", arguments: [0.0, 29.0, 54.0, 300.0])
    func resumesFromTheStart(position: TimeInterval) throws {
        let region = try #require(LoopRegion(from: 30, to: 54, duration: duration))

        #expect(region.resumePoint(from: position) == 30)
    }

    @Test("Converts to fractions for drawing")
    func convertsToFractions() throws {
        let region = try #require(LoopRegion(from: 90, to: 180, duration: duration))
        let fractions = try #require(region.fractions(ofDuration: duration))

        #expect(abs(fractions.lowerBound - 0.25) < 0.0001)
        #expect(abs(fractions.upperBound - 0.5) < 0.0001)
    }

    /// Seconds, not fractions, is the whole point of the type — the same eight bars are the same
    /// seconds in every bounce of a project. Drawn over a bounce of a different length the region
    /// therefore covers a different *fraction*, which is correct, and that is what this pins.
    @Test("Keeps its seconds when the bounce under it changes length")
    func keepsItsSecondsAcrossBounces() throws {
        let region = try #require(LoopRegion(from: 90, to: 180, duration: duration))
        let overLonger = try #require(region.fractions(ofDuration: 720))

        #expect(abs(overLonger.lowerBound - 0.125) < 0.0001)
        #expect(abs(overLonger.upperBound - 0.25) < 0.0001)
        #expect(region.start == 90, "The region itself is unchanged by being drawn")
    }

    /// Switching to a bounce that ends before the region starts: there is nothing to draw, and a
    /// clamped-to-the-end sliver would be a lie about where the loop is.
    @Test("Draws nothing over a bounce that is too short")
    func drawsNothingWhenPastTheEnd() throws {
        let region = try #require(LoopRegion(from: 90, to: 180, duration: duration))

        #expect(region.fractions(ofDuration: 60) == nil)
        #expect(region.fractions(ofDuration: 0) == nil)
    }
}
