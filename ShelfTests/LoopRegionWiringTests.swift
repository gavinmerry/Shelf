import AVFoundation
import Foundation
import ShelfCore
import Testing
@testable import Shelf

/// `BouncePlayer`'s half of loop-over-a-selection (GitHub #9).
///
/// `LoopRegionTests` in ShelfCore covers what a drag turns into. What is left is the wiring: that
/// selecting turns looping on, that the playhead ends up inside the region, that a region survives
/// switching bounces — which is the entire point of holding it in seconds — and that it does not
/// survive unloading.
///
/// Nothing here starts the engine or waits on playback. `load` and `seek` reschedule without
/// running it, so the suite needs no audio hardware and takes no real time. Gated all the same on
/// an output device existing, because `AVAudioEngine.mainMixerNode` is reached during `load` and a
/// runner with no audio device at all is not somewhere to find that out.
@MainActor
@Suite("Loop region wiring", .enabled(if: !AudioOutputDevices.available().isEmpty))
struct LoopRegionWiringTests {
    /// Long enough to select inside with room either side.
    private static let seconds: Double = 20

    private func makeBounce(
        _ name: String,
        seconds: Double = seconds,
        sampleRate: Double = 44_100
    ) throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-loop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name, isDirectory: false)

        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(sampleRate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            let samples = buffer.floatChannelData![channel]
            for frame in 0..<Int(frames) {
                samples[frame] = Float(sin(2 * .pi * 220 * Double(frame) / sampleRate)) * 0.2
            }
        }
        try file.write(from: buffer)
        return url
    }

    private func loadedPlayer(_ name: String = "mix v1.wav", seconds: Double = seconds) throws
        -> (BouncePlayer, URL)
    {
        let url = try makeBounce(name, seconds: seconds)
        let player = BouncePlayer()
        player.load(url)
        try #require(player.lastFailure == nil, "The generated bounce should load")
        try #require(player.duration > 0)
        return (player, url)
    }

    /// Selecting a stretch is asking for it to be looped. Leaving the toggle for a second click
    /// would make the first one look like it did nothing.
    @Test("Selecting a region turns looping on")
    func selectingTurnsLoopingOn() throws {
        let (player, _) = try loadedPlayer()
        #expect(!player.isLooping)

        player.setLoopRegion(from: 4, to: 9)

        #expect(player.isLooping)
        #expect(player.loopRegion?.start == 4)
        #expect(player.loopRegion?.end == 9)
    }

    /// The playhead has to be inside the region or the next play would run from outside it. At
    /// zero, a region starting at 4s means seeking to 4s.
    @Test("Selecting ahead of the playhead moves the playhead into it")
    func movesThePlayheadIntoTheRegion() throws {
        let (player, _) = try loadedPlayer()

        player.setLoopRegion(from: 12, to: 16)

        #expect(abs(player.position - 12) < 0.05, "Parked at 0, play would start outside the loop")
    }

    /// And must not move it when it is already inside: selecting a region around where you are is
    /// the common case, and losing the spot to do it would be a nuisance.
    @Test("Selecting around the playhead leaves it alone")
    func leavesThePlayheadInsideTheRegion() throws {
        let (player, _) = try loadedPlayer()
        player.seek(to: 10)
        #expect(abs(player.position - 10) < 0.05)

        player.setLoopRegion(from: 8, to: 14)

        #expect(abs(player.position - 10) < 0.05)
    }

    /// A mis-click while a loop is set must not throw the loop away — the drag is simply not a
    /// region, and the one already there stands.
    @Test("A drag too short to be a region leaves the existing one alone")
    func keepsTheRegionOnAMisclick() throws {
        let (player, _) = try loadedPlayer()
        player.setLoopRegion(from: 4, to: 9)

        player.setLoopRegion(from: 15, to: 15.01)

        #expect(player.loopRegion?.start == 4, "The mis-click should not have replaced the region")
        #expect(player.loopRegion?.end == 9)
    }

    /// Clearing goes back to looping the whole bounce rather than switching the mode off: the
    /// toggle is a separate control and the user did not touch it.
    @Test("Clearing the region leaves looping on")
    func clearingKeepsTheMode() throws {
        let (player, _) = try loadedPlayer()
        player.setLoopRegion(from: 4, to: 9)

        player.clearLoopRegion()

        #expect(player.loopRegion == nil)
        #expect(player.isLooping, "Clearing a region loops the whole bounce, it does not stop looping")
    }

    /// The reason the region is seconds and not fractions: the same eight bars are the same
    /// seconds in every bounce of a project, so switching mixes under a loop has to keep it.
    @Test("A region survives switching to another bounce")
    func survivesSwitchingBounces() throws {
        let (player, _) = try loadedPlayer("mix v1.wav")
        player.setLoopRegion(from: 4, to: 9)

        // A different length and a different sample count, which is the case that would catch a
        // region held in fractions or in frames.
        player.load(try makeBounce("mix v2.wav", seconds: 35))

        #expect(player.loopRegion?.start == 4, "Four seconds in is four seconds in, in either mix")
        #expect(player.loopRegion?.end == 9)
        #expect(player.isLooping)
    }

    /// A stretch of seconds with no file under it is not something to keep, and the waveform it
    /// was drawn over has gone.
    @Test("Unloading drops the region but keeps the mode")
    func unloadingDropsTheRegion() throws {
        let (player, _) = try loadedPlayer()
        player.setLoopRegion(from: 4, to: 9)

        player.unload()

        #expect(player.loopRegion == nil)
        #expect(player.isLooping, "Looping is a mode and survives; the region belonged to a bounce")
    }

    /// Nothing can be selected in a bounce whose length is not known yet, and asking for one must
    /// not turn looping on as a side effect.
    @Test("Selecting in an unloaded player does nothing")
    func refusesWithNothingLoaded() {
        let player = BouncePlayer()

        player.setLoopRegion(from: 4, to: 9)

        #expect(player.loopRegion == nil)
        #expect(!player.isLooping)
    }

    /// The region has to reach the engine, not merely be recorded. Everything else in this suite
    /// would pass unchanged if `setLoopRegion` only ever updated its own properties.
    @Test("The region reaches the engine")
    func reachesTheEngine() throws {
        let (player, _) = try loadedPlayer()
        #expect(player.effectiveLoopEnd == nil, "Nothing set, so playback runs to the end of the file")

        player.setLoopRegion(from: 4, to: 9)

        #expect(player.effectiveLoopEnd == 9)
    }

    /// And has to be re-derived for each bounce. It is held in seconds; the engine schedules in
    /// frames, and the frame nine seconds in is a different number in a 48k bounce than in a 44.1k
    /// one. Nothing but this would catch a region that was kept but never re-pushed.
    @Test("The region is re-derived against each bounce")
    func reDerivesAcrossBounces() throws {
        let (player, _) = try loadedPlayer("mix 44k.wav")
        player.setLoopRegion(from: 4, to: 9)
        #expect(player.effectiveLoopEnd == 9)

        player.load(try makeBounce("mix 48k.wav", seconds: 35, sampleRate: 48_000))

        #expect(player.sampleRate == 48_000, "The second bounce should be the 48k one")
        #expect(player.effectiveLoopEnd == 9, "Nine seconds is nine seconds at either rate")
    }

    /// The case that nearly shipped broken: a segment is already scheduled, and the playhead is
    /// inside the new region, so nothing *looks* like it needs doing. Without a reschedule the
    /// engine keeps the segment it has — one that runs to the end of the file — and pressing play
    /// ignores the loop entirely.
    ///
    /// By hand that is: play, pause, shift-drag a region around where you stopped, play.
    @Test("A region selected over an existing schedule still takes effect")
    func reschedulesOverAnExistingSegment() throws {
        let (player, _) = try loadedPlayer()
        // Leaves the engine holding a segment that runs to the end of the file, exactly as a
        // play-then-pause would.
        player.seek(to: 10)

        player.setLoopRegion(from: 8, to: 14)

        #expect(player.effectiveLoopEnd == 14, "The scheduled segment should end at the region")
        #expect(abs(player.position - 10) < 0.05, "And the playhead should not have moved")
    }

    /// Switching looping off lets the rest of the bounce play without forgetting the region, so
    /// switching it back on resumes the same loop.
    @Test("Turning looping off releases the end but keeps the region")
    func togglingOffReleasesTheEnd() throws {
        let (player, _) = try loadedPlayer()
        player.setLoopRegion(from: 4, to: 9)

        player.isLooping = false

        #expect(player.effectiveLoopEnd == nil, "The rest of the bounce should play")
        #expect(player.loopRegion?.end == 9, "And the region should still be there")

        player.isLooping = true

        #expect(player.effectiveLoopEnd == 9)
    }

    /// A region is clamped to the bounce it is set against, so a drag off the end of a short one
    /// cannot ask the engine for frames the file does not have.
    @Test("A region cannot run past the end of the bounce")
    func clampsToTheBounce() throws {
        let (player, _) = try loadedPlayer(seconds: 5)

        player.setLoopRegion(from: 2, to: 90)

        #expect(player.loopRegion?.end == player.duration)
    }
}

/// That a loop end actually reaches the scheduled segment (GitHub #9).
///
/// The suite above proves the bookkeeping — which region is set, where the playhead goes. None of
/// it proves the engine stops anywhere different, and bookkeeping that never reached the schedule
/// would satisfy every one of those tests while the loop played the whole bounce. This is the
/// number the segment was scheduled with, which is the thing that makes a loop a loop.
///
/// At the engine rather than through `BouncePlayer` because the engine owns the sample rate, so
/// this covers the seconds-to-frames conversion as well as the schedule. Still no playback: `seek`
/// reschedules without starting the engine.
@MainActor
@Suite("Loop end reaches the schedule", .enabled(if: !AudioOutputDevices.available().isEmpty))
struct LoopStopFrameTests {
    private let rate: Double = 44_100

    private func loadedEngine(seconds: Double = 20) throws -> BouncePlaybackEngine {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-stop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("tone.wav", isDirectory: false)

        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<2 {
            let samples = buffer.floatChannelData![channel]
            for frame in 0..<Int(frames) {
                samples[frame] = Float(sin(2 * .pi * 220 * Double(frame) / rate)) * 0.2
            }
        }
        // In its own scope so the file is closed before it is read back. An `AVAudioFile` open for
        // writing flushes when it deallocates; read while it is still open, the same path decodes
        // as a zero-frame file and `load` rejects it as empty. (`makeBounce` above gets this for
        // free by returning before the URL is used.)
        func write() throws {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        try write()

        let engine = BouncePlaybackEngine(meter: PlaybackMeter { _ in })
        try engine.load(url)
        return engine
    }

    /// With nothing set, the segment runs to the end of the file — the behaviour that shipped, and
    /// the baseline the tests below are a departure from.
    @Test("Plays to the end of the file by default")
    func defaultsToTheWholeFile() throws {
        let engine = try loadedEngine()
        engine.seek(toTime: 0)

        #expect(engine.segmentEnd == engine.totalFrames)
    }

    /// The payoff: a stop time in seconds becomes the frame the schedule ends on.
    @Test("A stop time ends the segment there")
    func stopTimeShortensTheSegment() throws {
        let engine = try loadedEngine()

        engine.setStopTime(9)
        engine.seek(toTime: 4)

        #expect(engine.segmentEnd == AVAudioFramePosition(9 * rate))
        #expect(engine.segmentEnd < engine.totalFrames, "Nine seconds into a twenty-second file")
    }

    /// Changing the region while something is already scheduled has to take effect on the next
    /// seek, not after the current pass. `BouncePlayer` is what performs that seek.
    @Test("A new stop time replaces the old one")
    func replacesAnEarlierStopTime() throws {
        let engine = try loadedEngine()
        engine.setStopTime(9)
        engine.seek(toTime: 4)

        engine.setStopTime(15)
        engine.seek(toTime: 4)

        #expect(engine.segmentEnd == AVAudioFramePosition(15 * rate))
    }

    /// Setting a stop time while a segment is already scheduled: the new end only reaches the
    /// schedule on the next seek, which is why `BouncePlayer` performs one.
    @Test("A stop time set after a schedule takes effect on the next seek")
    func appliesOverAnExistingSchedule() throws {
        let engine = try loadedEngine()
        engine.seek(toTime: 10)
        #expect(engine.segmentEnd == engine.totalFrames)

        engine.setStopTime(14)
        #expect(engine.segmentEnd == engine.totalFrames, "Not yet — the old segment is still playing")

        engine.seek(toTime: 10)

        #expect(engine.segmentEnd == AVAudioFramePosition(14 * rate))
    }

    /// Clearing goes back to the whole file rather than leaving the last region in force.
    @Test("Clearing the stop time restores the whole file")
    func clearingRestoresTheFile() throws {
        let engine = try loadedEngine()
        engine.setStopTime(9)
        engine.seek(toTime: 4)

        engine.setStopTime(nil)
        engine.seek(toTime: 4)

        #expect(engine.segmentEnd == engine.totalFrames)
    }

    /// A stop time past the end of the file must not schedule frames the file does not have.
    @Test("A stop time past the end is clamped to it")
    func clampsPastTheEnd() throws {
        let engine = try loadedEngine()

        engine.setStopTime(500)
        engine.seek(toTime: 0)

        #expect(engine.segmentEnd == engine.totalFrames)
    }

    /// The conversion is per file. The same nine seconds is a different frame number in a 48k
    /// bounce, which is what would go wrong if a caller cached frames instead of seconds.
    @Test("Converts against the loaded file's own sample rate")
    func convertsAgainstTheFilesRate() throws {
        let engine = try loadedEngine()

        engine.setStopTime(9)
        engine.seek(toTime: 0)
        let at44k = engine.segmentEnd

        #expect(at44k == AVAudioFramePosition(9 * 44_100))
        #expect(at44k != AVAudioFramePosition(9 * 48_000), "A fixed rate would give this")
    }
}
