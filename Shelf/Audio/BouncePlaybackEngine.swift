import AVFoundation
import Foundation

/// `AVAudioEngine` playback of one bounce, with frame-accurate seeking and a metering tap.
///
/// Main-actor isolated: every member must be touched from the main actor. The only things that
/// cross threads are the tap block (which talks to `PlaybackMeter`, not to this class) and the
/// schedule completion handler, which hops back to the main actor before doing anything.
@MainActor
final class BouncePlaybackEngine {
    private static let tapFrames: AVAudioFrameCount = 4_096
    private static let seekFadeMilliseconds = 2
    private static let seekFadeSteps = 6

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let meter: PlaybackMeter

    private var file: AVAudioFile?
    private(set) var properties: AudioFileProperties?
    private(set) var isPlaying = false

    /// Absolute frame the currently scheduled segment starts at.
    private var segmentStart: AVAudioFramePosition = 0
    /// Absolute frame it ends at — the end of the file unless a loop end is set.
    ///
    /// Readable so a test can see where the schedule *actually* stopped. Every other way of
    /// checking a loop end took effect means playing a bounce and watching the clock, which is a
    /// timing test; this is the number the segment was scheduled with.
    private(set) var segmentEnd: AVAudioFramePosition = 0
    /// Frames into that segment, frozen while paused.
    private var pausedOffset: AVAudioFramePosition = 0
    private var needsSchedule = true
    private var scheduleGeneration: UInt64 = 0
    private var volumeRamp: Task<Void, Never>?
    private var hasPinnedDevice = false
    private var tapInstalled = false

    /// Where playback stops, when that is not the end of the file (GitHub #9).
    ///
    /// Only the *end*: looping back to a start is the caller's business, because that is the same
    /// seek-and-play the user performs by hand and there is no reason for the engine to learn a
    /// second way of doing it. Changing this does not disturb an already-scheduled segment — seek
    /// to reschedule, which `BouncePlayer` does.
    private(set) var stopFrame: AVAudioFramePosition? {
        didSet {
            guard oldValue != stopFrame else { return }
            // A segment that has already finished must not be treated as still valid for the new
            // end, which may be further on than the old one.
            if needsSchedule { segmentEnd = resolvedStopFrame }
        }
    }

    /// Sets `stopFrame` from a time, or clears it.
    ///
    /// In seconds because the sample rate lives here: a caller converting for itself would be
    /// reading `properties` to duplicate `seek(toTime:)`, and would get a 48k bounce's frame
    /// numbers wrong the first time it was handed a 44.1k one.
    func setStopTime(_ seconds: TimeInterval?) {
        let rate = properties?.sampleRate ?? 0
        guard let seconds, rate > 0 else {
            stopFrame = nil
            return
        }
        stopFrame = AVAudioFramePosition((seconds * rate).rounded())
    }

    /// Called on the main actor when the bounce plays through to `stopFrame`, or to its end.
    var onPlaybackFinished: (@MainActor () -> Void)?

    init(meter: PlaybackMeter) {
        self.meter = meter
        engine.attach(player)
        _ = engine.mainMixerNode
    }

    var totalFrames: AVAudioFramePosition {
        AVAudioFramePosition(properties?.frameCount ?? 0)
    }

    var duration: TimeInterval {
        properties?.duration ?? 0
    }

    /// Where the engine last rendered from. Accurate to one render quantum (512 frames on the
    /// built-in output), and it leads what the listener hears by the output buffer's latency.
    var currentFrame: AVAudioFramePosition {
        let offset = isPlaying ? liveOffset() : pausedOffset
        return min(totalFrames, max(0, segmentStart + offset))
    }

    var currentTime: TimeInterval {
        let rate = properties?.sampleRate ?? 0
        return rate > 0 ? Double(currentFrame) / rate : 0
    }

    // MARK: - Loading

    func load(_ url: URL) throws {
        let newFile = try AudioFileDecoder.open(url)
        let newProperties = AudioFileDecoder.declaredProperties(of: newFile)
        guard newProperties.frameCount > 0, newProperties.channelCount > 0 else {
            throw AudioDecodeError.emptyFile(path: url.path)
        }

        volumeRamp?.cancel()
        scheduleGeneration &+= 1
        player.stop()
        removeTap()
        let wasRunning = engine.isRunning
        if wasRunning { engine.stop() }

        engine.connect(player, to: engine.mainMixerNode, format: newFile.processingFormat)
        installTap()

        file = newFile
        properties = newProperties
        segmentStart = 0
        // Against the new file's length. A stop frame set for the previous bounce is a frame
        // number at the previous bounce's sample rate; `BouncePlayer` re-derives it from seconds
        // after this returns, and nothing is scheduled until then.
        segmentEnd = resolvedStopFrame
        pausedOffset = 0
        needsSchedule = true
        isPlaying = false
        player.volume = 1
        meter.reset()
        meter.setCapturing(false)
        meter.start()
    }

    func unload() {
        volumeRamp?.cancel()
        scheduleGeneration &+= 1
        player.stop()
        removeTap()
        engine.stop()
        meter.stop()
        file = nil
        properties = nil
        segmentStart = 0
        segmentEnd = 0
        pausedOffset = 0
        needsSchedule = true
        isPlaying = false
    }

    // MARK: - Transport

    func play() throws {
        guard file != nil, totalFrames > 0 else { return }
        guard !isPlaying else { return }
        if needsSchedule {
            // Restart from the top once the bounce has played out. `segmentEnd` rather than
            // `totalFrames` so a loop end counts too: parked exactly on it, there is nothing left
            // to schedule and play would otherwise do nothing at all.
            let from = currentFrame >= segmentEnd ? 0 : currentFrame
            schedule(from: from)
        }
        guard !needsSchedule else { return }
        try startEngineIfNeeded()
        meter.setCapturing(true)
        player.play()
        isPlaying = true
    }

    func pause() {
        guard isPlaying else { return }
        pausedOffset = liveOffset()
        player.pause()
        isPlaying = false
        meter.setCapturing(false)
    }

    /// Stops and rewinds to the start.
    func stop() {
        volumeRamp?.cancel()
        scheduleGeneration &+= 1
        player.stop()
        isPlaying = false
        segmentStart = 0
        segmentEnd = resolvedStopFrame
        pausedOffset = 0
        needsSchedule = true
        player.volume = 1
        meter.setCapturing(false)
        meter.reset()
    }

    /// Reschedules from `frame`. Position stays correct across any number of seeks because the
    /// player's own sample clock is only ever read relative to `segmentStart`, which this resets.
    func seek(toFrame frame: AVAudioFramePosition) {
        guard file != nil, totalFrames > 0 else { return }
        let wasPlaying = isPlaying

        volumeRamp?.cancel()
        // Silence first: the new segment starts at an arbitrary sample value, which clicks.
        player.volume = 0
        scheduleGeneration &+= 1
        player.stop()
        isPlaying = false
        meter.reset()

        schedule(from: frame)

        if wasPlaying, !needsSchedule, (try? startEngineIfNeeded()) != nil {
            meter.setCapturing(true)
            player.play()
            isPlaying = true
        }
        rampVolumeIn()
    }

    func seek(toTime seconds: TimeInterval) {
        let rate = properties?.sampleRate ?? 0
        guard rate > 0 else { return }
        seek(toFrame: AVAudioFramePosition((seconds * rate).rounded()))
    }

    // MARK: - Output device

    /// Switching device needs the engine stopped, so this stops it, repoints the output unit and
    /// resumes from the same frame.
    func applyOutputSelection(_ selection: AudioOutputSelection) throws {
        let target: AudioDeviceID?
        switch selection {
        case .systemDefault:
            target = hasPinnedDevice ? AudioOutputDevices.systemDefaultDeviceID() : nil
        case .device:
            target = try AudioOutputDevices.resolve(selection)
        }
        guard let target else { return }

        let unit = engine.outputNode.auAudioUnit
        guard unit.deviceID != target || !engine.isRunning else {
            hasPinnedDevice = true
            return
        }

        let resumeFrame = currentFrame
        let wasPlaying = isPlaying
        pause()

        volumeRamp?.cancel()
        scheduleGeneration &+= 1
        player.stop()
        engine.stop()

        do {
            try unit.setDeviceID(target)
        } catch {
            throw AudioOutputDeviceError.couldNotSelect(
                name: AudioOutputDevices.available().first { $0.deviceID == target }?.name ?? "the device",
                reason: error.localizedDescription
            )
        }
        hasPinnedDevice = true

        segmentStart = resumeFrame
        pausedOffset = 0
        needsSchedule = true
        player.volume = 1
        if wasPlaying { try play() }
    }

    // MARK: - Internals

    /// `stopFrame` clamped into the file, defaulting to its end.
    private var resolvedStopFrame: AVAudioFramePosition {
        let total = totalFrames
        guard let stopFrame else { return total }
        return min(max(0, stopFrame), total)
    }

    private func startEngineIfNeeded() throws {
        guard !engine.isRunning else { return }
        engine.prepare()
        try engine.start()
    }

    private func schedule(from frame: AVAudioFramePosition) {
        guard let file else { return }
        let total = totalFrames
        let end = resolvedStopFrame
        let start = min(max(0, frame), total)
        segmentStart = start
        pausedOffset = 0

        let remaining = end - start
        // Derived from the count the segment is scheduled with, never assigned alongside it. The
        // two are the same fact — where playback stops — and holding them separately let them
        // disagree: a segment could be scheduled to the end of the file while `segmentEnd` said
        // otherwise, which is a loop end that reads as applied and is not.
        segmentEnd = start + max(0, remaining)
        guard remaining > 0 else {
            needsSchedule = true
            return
        }
        needsSchedule = false
        scheduleGeneration &+= 1
        let generation = scheduleGeneration
        player.scheduleSegment(
            file,
            startingFrame: start,
            frameCount: AVAudioFrameCount(remaining),
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            // Also fires when `stop()` discards the segment, hence the generation check.
            Task { @MainActor in self?.finishIfCurrent(generation) }
        }
    }

    private func finishIfCurrent(_ generation: UInt64) {
        guard generation == scheduleGeneration else { return }
        scheduleGeneration &+= 1
        player.stop()
        isPlaying = false
        // The segment's end, which is the file's end only when no loop end is set. Parking at
        // `totalFrames` would have the playhead jump to the end of the waveform every time a
        // loop region played out.
        segmentStart = segmentEnd
        pausedOffset = 0
        needsSchedule = true
        meter.setCapturing(false)
        onPlaybackFinished?()
    }

    private func liveOffset() -> AVAudioFramePosition {
        guard
            let nodeTime = player.lastRenderTime,
            let playerTime = player.playerTime(forNodeTime: nodeTime)
        else {
            return pausedOffset
        }
        return max(0, playerTime.sampleTime)
    }

    private func rampVolumeIn() {
        guard isPlaying else {
            player.volume = 1
            return
        }
        volumeRamp = Task { @MainActor [weak self] in
            for step in 1...Self.seekFadeSteps {
                try? await Task.sleep(for: .milliseconds(Self.seekFadeMilliseconds))
                guard let self, !Task.isCancelled else { return }
                self.player.volume = Float(step) / Float(Self.seekFadeSteps)
            }
        }
    }

    private func installTap() {
        guard !tapInstalled else { return }
        let meter = self.meter
        // AVFAudio calls this on its realtime queue. Written inline in a @MainActor method the
        // closure inherits that isolation, and the concurrency runtime traps on the very first
        // buffer (_dispatch_assert_queue_fail). @Sendable makes it nonisolated, which is what a
        // realtime callback has to be — the same trap DESIGN.md §4.1 records for FSEvents.
        let tap: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { buffer, _ in
            meter.ingest(buffer)
        }
        player.installTap(onBus: 0, bufferSize: Self.tapFrames, format: nil, block: tap)
        tapInstalled = true
    }

    private func removeTap() {
        guard tapInstalled else { return }
        player.removeTap(onBus: 0)
        tapInstalled = false
    }
}
