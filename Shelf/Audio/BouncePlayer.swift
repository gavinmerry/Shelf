import AVFoundation
import Foundation
import Observation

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
    var isLooping = false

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
    }

    func unload() {
        stopPositionUpdates()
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
        position = duration
        levels = .silent
        guard isLooping, hasBounce else { return }
        seek(to: 0)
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
