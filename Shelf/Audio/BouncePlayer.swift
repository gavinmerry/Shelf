import AVFoundation
import Foundation
import Observation
import ShelfCore

struct PlaybackFailure: Identifiable, Sendable, Equatable {
    let id = UUID()
    let message: String
}

/// The player bar's model: everything the UI binds to for playing a bounce (DESIGN.md §7).
///
/// **Everything here is main-actor-bound.** Read and write it from the main actor only; the
/// engine, the metering tap and the output-device watcher all marshal back here before touching a
/// property. `position` and `levels` are refreshed about 30 times a second while playing, so
/// binding a waveform playhead or a meter straight to them is the intended use.
@MainActor
@Observable
final class BouncePlayer {
    private(set) var currentBounce: URL?
    /// Set by `load(_:analysis:)`; lets the bar show integrated LUFS, true peak and the waveform
    /// without going back to the store.
    private(set) var loadedAnalysis: BounceAnalysis?

    private(set) var isPlaying = false
    /// Seconds. Updated ~30 Hz while playing, and driven by `scrub(to:)` while scrubbing.
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var sampleRate: Double = 0
    private(set) var frameCount: Int = 0

    /// Live L/R peak, momentary and short-term loudness and correlation. `.silent` when not playing.
    private(set) var levels: MeterSnapshot = .silent

    private(set) var outputDevices: [AudioOutputDevice] = []
    /// System default, or a specific device. Persist `AudioOutputSelection.uid`, not the device ID.
    var outputSelection: AudioOutputSelection = .systemDefault {
        didSet {
            guard oldValue != outputSelection else { return }
            applyOutputSelection()
        }
    }

    /// Start again from the top when the bounce plays out. A window-wide mode rather than a
    /// per-bounce one: comparing the same eight bars of two mixes means leaving it on while
    /// switching between them.
    var isLooping = false {
        didSet {
            guard oldValue != isLooping else { return }
            // Turning loop off mid-region has to let the rest of the bounce play, and turning it
            // on has to take effect without waiting for the current pass to finish.
            applyLoopRegion()
        }
    }

    /// The stretch of the bounce looping stays inside, or nil to loop the whole thing
    /// (GitHub #9). Window-wide for the same reason `isLooping` is, and held in seconds so the
    /// same eight bars stay the same eight bars when another bounce is selected under it.
    ///
    /// Only in effect while `isLooping`: a region on its own silently truncating playback would be
    /// a surprise, and the toggle is where people will look for the switch.
    private(set) var loopRegion: LoopRegion?

    /// The end playback is actually scheduled to stop at, in seconds, or nil for the end of the
    /// file.
    ///
    /// Not the same question as `loopRegion`: that is what was asked for, this is what is in
    /// force, and they differ whenever looping is switched off with a region still selected. Also
    /// the only way from outside to see that the region reached the engine at all — the rest of
    /// this type's loop state would look identical if it never did.
    /// Deliberately read from the *scheduled* segment rather than from the requested stop frame.
    /// A request the engine never rescheduled against is a loop end that reads as applied and is
    /// not, which is the whole failure this exists to make visible.
    var effectiveLoopEnd: TimeInterval? {
        guard sampleRate > 0, engine.stopFrame != nil else { return nil }
        return Double(engine.segmentEnd) / sampleRate
    }

    private(set) var isScrubbing = false
    private(set) var lastFailure: PlaybackFailure?

    @ObservationIgnored private var meter: PlaybackMeter!
    @ObservationIgnored private var engine: BouncePlaybackEngine!
    @ObservationIgnored private var deviceWatcher: AudioOutputDeviceWatcher?
    @ObservationIgnored private var positionTask: Task<Void, Never>?
    @ObservationIgnored private var resumeAfterScrub = false

    init() {
        meter = PlaybackMeter { [weak self] snapshot in
            // DispatchQueue.main rather than an unstructured Task: FIFO, so a late snapshot can
            // never overwrite a newer one.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.levels = snapshot }
            }
        }
        engine = BouncePlaybackEngine(meter: meter)
        engine.onPlaybackFinished = { [weak self] in self?.handlePlaybackFinished() }
        outputDevices = AudioOutputDevices.available()
        deviceWatcher = AudioOutputDeviceWatcher { [weak self] in self?.handleDeviceChange() }
    }

    deinit {
        positionTask?.cancel()
    }

    var progress: Double {
        duration > 0 ? min(1, max(0, position / duration)) : 0
    }

    var hasBounce: Bool { currentBounce != nil }

    /// Device the engine is actually using, resolved from `outputSelection`.
    var effectiveOutputDevice: AudioOutputDevice? {
        switch outputSelection {
        case .systemDefault:
            return AudioOutputDevices.systemDefault()
        case let .device(uid):
            return outputDevices.first { $0.id == uid } ?? AudioOutputDevices.systemDefault()
        }
    }

    // MARK: - Loading

    func load(_ url: URL, analysis: BounceAnalysis? = nil) {
        stopPositionUpdates()
        do {
            try engine.load(url)
        } catch {
            currentBounce = nil
            loadedAnalysis = nil
            duration = 0
            sampleRate = 0
            frameCount = 0
            position = 0
            isPlaying = false
            levels = .silent
            report(error)
            return
        }
        currentBounce = url
        loadedAnalysis = analysis
        duration = engine.duration
        sampleRate = engine.properties?.sampleRate ?? 0
        frameCount = engine.properties?.frameCount ?? 0
        position = 0
        isPlaying = false
        levels = .silent
        lastFailure = nil
        applyOutputSelection()
        // The region is seconds; the engine wants frames, and the frame number depends on this
        // file's sample rate. Re-derived here so a region set against a 48k bounce does not loop
        // somewhere else in a 44.1k one.
        applyLoopRegion()
    }

    func unload() {
        stopPositionUpdates()
        // The region belonged to a bounce that is no longer loaded. `isLooping` is a mode and
        // survives; a stretch of seconds with no file under it is not something to keep.
        loopRegion = nil
        engine.setStopTime(nil)
        engine.unload()
        currentBounce = nil
        loadedAnalysis = nil
        isPlaying = false
        position = 0
        duration = 0
        sampleRate = 0
        frameCount = 0
        levels = .silent
    }

    // MARK: - Transport

    func play() {
        guard hasBounce else { return }
        // Pressing play parked outside the loop — at the end of the file, or before a region
        // selected further on — plays the region rather than nothing. Scrubbing out of a region
        // and pressing play is the way to get here; selecting one already reschedules.
        if isLooping, let loopRegion {
            let resume = loopRegion.resumePoint(from: position)
            if resume != position { seek(to: resume) }
        }
        do {
            try engine.play()
        } catch {
            report(error)
            return
        }
        isPlaying = engine.isPlaying
        if isPlaying { startPositionUpdates() }
    }

    func pause() {
        engine.pause()
        isPlaying = false
        stopPositionUpdates()
        position = engine.currentTime
    }

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    /// Stops and rewinds to the start.
    func stop() {
        engine.stop()
        isPlaying = false
        stopPositionUpdates()
        position = 0
        levels = .silent
    }

    func seek(to seconds: TimeInterval) {
        guard hasBounce, duration > 0 else { return }
        let clamped = min(max(0, seconds), duration)
        engine.seek(toTime: clamped)
        isPlaying = engine.isPlaying
        position = engine.currentTime
        if isPlaying { startPositionUpdates() } else { stopPositionUpdates() }
    }

    // MARK: - Looping

    /// Sets the region to loop, and turns looping on — selecting a stretch of a bounce is asking
    /// for it to be looped, and a selection that did nothing until a second click would read as
    /// broken.
    ///
    /// Takes the two ends of a drag in either order; `LoopRegion` is what decides whether they
    /// amount to a loop at all. A drag too short to be one leaves any existing region alone rather
    /// than clearing it, so a mis-click while a loop is set does not lose the loop.
    func setLoopRegion(from: TimeInterval, to: TimeInterval) {
        guard let region = LoopRegion(from: from, to: to, duration: duration) else { return }
        loopRegion = region
        // One or the other, never both: `isLooping` applies the region from its own `didSet`, and
        // doing it twice means two seeks and two volume fades for one drag.
        if isLooping { applyLoopRegion() } else { isLooping = true }
    }

    func clearLoopRegion() {
        guard loopRegion != nil else { return }
        loopRegion = nil
        applyLoopRegion()
    }

    /// Pushes the region's end to the engine and moves the playhead inside it.
    ///
    /// Reschedules when the engine is running, because the segment it is already playing was
    /// scheduled against the old end and would otherwise run to that one. A seek to where the
    /// playhead already is does exactly that, with the same click-free fade as any other seek.
    private func applyLoopRegion() {
        let effective = isLooping ? loopRegion : nil
        engine.setStopTime(effective?.end)

        guard hasBounce else { return }
        // Unconditionally, including when nothing is playing and the playhead is already inside
        // the region. The engine may be holding a segment scheduled against the *previous* end —
        // play, pause, then select a region around where you stopped, and resuming would run to
        // the end of the file with the loop end silently ignored. A seek is what reschedules.
        seek(to: effective?.resumePoint(from: position) ?? position)
    }

    // MARK: - Scrubbing
    //
    // A drag is: beginScrubbing() → scrub(to:) as the pointer moves → endScrubbing(). Audio pauses
    // for the drag and resumes afterwards if it was playing. `isPlaying` reads false during the
    // drag; use `isScrubbing` if the play button should keep its pause icon.

    func beginScrubbing() {
        guard hasBounce, !isScrubbing else { return }
        resumeAfterScrub = isPlaying
        isScrubbing = true
        if isPlaying { pause() }
    }

    func scrub(to seconds: TimeInterval) {
        guard hasBounce, duration > 0 else { return }
        position = min(max(0, seconds), duration)
    }

    func endScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        let target = position
        engine.seek(toTime: target)
        position = target
        if resumeAfterScrub { play() }
        resumeAfterScrub = false
    }

    // MARK: - Output devices

    func refreshOutputDevices() {
        outputDevices = AudioOutputDevices.available()
    }

    private func applyOutputSelection() {
        do {
            try engine.applyOutputSelection(outputSelection)
            isPlaying = engine.isPlaying
        } catch {
            report(error)
        }
    }

    private func handleDeviceChange() {
        refreshOutputDevices()
        if let uid = outputSelection.uid, !outputDevices.contains(where: { $0.id == uid }) {
            // Chosen interface unplugged: fall back rather than go silent.
            outputSelection = .systemDefault
            return
        }
        applyOutputSelection()
    }

    // MARK: - Internals

    /// Called on the main actor once the engine has played the last buffer, never from the
    /// realtime thread — so restarting a loop here is the same work as the user pressing
    /// jump-to-start and then play.
    private func handlePlaybackFinished() {
        isPlaying = false
        stopPositionUpdates()
        // The engine's own idea of where it stopped, which is the end of the loop region when
        // there is one and the end of the file when there is not. Assigning `duration` here sent
        // the playhead to the end of the waveform every time a region played out.
        position = engine.currentTime
        levels = .silent
        guard isLooping, hasBounce else { return }
        seek(to: loopRegion?.start ?? 0)
        play()
    }

    private func startPositionUpdates() {
        guard positionTask == nil else { return }
        positionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, !Task.isCancelled else { return }
                guard self.isPlaying, !self.isScrubbing else { return }
                self.position = self.engine.currentTime
            }
        }
    }

    private func stopPositionUpdates() {
        positionTask?.cancel()
        positionTask = nil
    }

    private func report(_ error: any Error) {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        lastFailure = PlaybackFailure(message: message)
    }
}
