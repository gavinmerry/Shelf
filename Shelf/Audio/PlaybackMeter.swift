import AVFoundation
import Foundation
import ShelfCore
import ShelfPlatform
import os

/// One frame of meter data for the player bar (DESIGN.md §7). `-Double.infinity` means silence.
struct MeterSnapshot: Sendable, Equatable {
    var leftPeakDBFS: Double = -.infinity
    var rightPeakDBFS: Double = -.infinity
    var momentaryLUFS: Double = -.infinity
    var shortTermLUFS: Double = -.infinity
    var correlation: Double = 0
    /// False once playback has stopped and the meters have fallen back to silence.
    var isLive: Bool = false

    static let silent = MeterSnapshot()
}

/// Live L/R peak and loudness metering from an `AVAudioEngine` tap.
///
/// Two threads, one job each:
///
/// * **Producer** — the tap block. Copies the buffer into a preallocated ring and publishes a
///   cursor. No allocation, no `await`, no actor isolation, and it never waits: the only shared
///   state is three integers behind a `trylock`, and a failed trylock just defers the publish to
///   the next buffer (the samples are already in the ring).
/// * **Consumer** — a private serial queue ticking at `updatesPerSecond`. It owns the
///   `LoudnessAnalyzer`, which is a mutable non-`Sendable` class, and is the only thread that ever
///   touches it. Offline analysis uses its own separate instance.
///
/// `onUpdate` is called on the consumer queue, once per tick, whether or not audio arrived — so
/// the peaks decay and the UI sees silence after playback ends.
final class PlaybackMeter: @unchecked Sendable {
    static let maxChannels = 8
    static let updatesPerSecond = 30.0

    private static let ringFrames = 65_536
    private static let peakDecayDBPerSecond = 20.0

    private struct Shared {
        var published = 0
        var consumed = 0
        var sampleRate: Double = 0
        var channelCount = 0
        var capturing = false
        var resetToken: UInt64 = 0
    }

    private struct Drain: Sendable {
        var frames = 0
        var channelCount = 0
        var sampleRate: Double = 0
        var resetToken: UInt64 = 0
        var overran = false
    }

    private let onUpdate: @Sendable (MeterSnapshot) -> Void

    private let storage: UnsafeMutablePointer<Float>
    private let scratch: UnsafeMutablePointer<Float>
    private let lock = OSAllocatedUnfairLock(initialState: Shared())

    /// Producer thread only.
    private var producerCursor = 0

    private let queue = DispatchQueue(label: "com.gavinmerry.Shelf.playback-meter", qos: .userInitiated)
    private var timer: DispatchSourceTimer?

    /// Consumer queue only.
    private var analyzer: LoudnessAnalyzer?
    private var analyzerFormat: AudioFormat?
    private var analyzerToken: UInt64 = .max
    private var heldPeaks: [Double]
    private var ticksSinceAudio = 0

    init(onUpdate: @escaping @Sendable (MeterSnapshot) -> Void) {
        self.onUpdate = onUpdate
        let capacity = Self.maxChannels * Self.ringFrames
        self.storage = .allocate(capacity: capacity)
        self.storage.initialize(repeating: 0, count: capacity)
        self.scratch = .allocate(capacity: capacity)
        self.scratch.initialize(repeating: 0, count: capacity)
        self.heldPeaks = [Double](repeating: 0, count: Self.maxChannels)
    }

    deinit {
        timer?.cancel()
        storage.deallocate()
        scratch.deallocate()
    }

    // MARK: - Control (main actor in practice; safe from anywhere)

    func start() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        let interval = 1.0 / Self.updatesPerSecond
        source.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(4))
        source.setEventHandler { [weak self] in self?.tick() }
        timer = source
        source.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        setCapturing(false)
    }

    func setCapturing(_ capturing: Bool) {
        lock.withLock { state in
            state.capturing = capturing
            if capturing {
                state.consumed = state.published
                state.resetToken &+= 1
            }
        }
    }

    /// Discards buffered audio and the analyzer's filter history. Call on seek: K-weighting state
    /// from before the jump would otherwise bleed into the first 400 ms after it.
    func reset() {
        lock.withLock { state in
            state.consumed = state.published
            state.resetToken &+= 1
        }
    }

    // MARK: - Producer (render thread)

    func ingest(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0, frames <= Self.ringFrames else { return }
        let channelCount = min(Int(buffer.format.channelCount), Self.maxChannels)
        guard channelCount > 0 else { return }
        let sampleRate = buffer.format.sampleRate

        guard lock.withLockIfAvailable({ $0.capturing }) ?? true else { return }

        let start = producerCursor % Self.ringFrames
        let head = min(frames, Self.ringFrames - start)
        for channel in 0..<channelCount {
            let base = storage + channel * Self.ringFrames
            let source = data[channel]
            (base + start).update(from: source, count: head)
            if head < frames {
                base.update(from: source + head, count: frames - head)
            }
        }
        producerCursor += frames

        lock.withLockIfAvailable { state in
            state.published = self.producerCursor
            state.sampleRate = sampleRate
            state.channelCount = channelCount
        }
    }

    // MARK: - Consumer

    private func tick() {
        let drain = drainIntoScratch()

        if drain.resetToken != analyzerToken || drain.overran {
            analyzer = nil
            analyzerFormat = nil
            analyzerToken = drain.resetToken
            for index in heldPeaks.indices { heldPeaks[index] = 0 }
        }

        if drain.frames > 0, drain.channelCount > 0, drain.sampleRate > 0 {
            let format = AudioFormat(sampleRate: drain.sampleRate, channelCount: drain.channelCount)
            if analyzerFormat != format {
                analyzer = LoudnessAnalyzer(
                    format: format, peakBuckets: 1, kernels: AccelerateAudioKernels())
                analyzerFormat = format
            }
            let views = (0..<drain.channelCount).map {
                UnsafeBufferPointer(start: scratch + $0 * Self.ringFrames, count: drain.frames)
            }
            analyzer?.append(views, frameCount: drain.frames)

            for channel in 0..<drain.channelCount {
                let base = scratch + channel * Self.ringFrames
                var peak: Float = 0
                for index in 0..<drain.frames {
                    let magnitude = abs(base[index])
                    if magnitude > peak { peak = magnitude }
                }
                heldPeaks[channel] = max(Double(peak), heldPeaks[channel] * Self.decayFactor)
            }
            ticksSinceAudio = 0
        } else {
            for index in heldPeaks.indices { heldPeaks[index] *= Self.decayFactor }
            ticksSinceAudio += 1
        }

        let channelCount = max(1, drain.channelCount)
        let live = ticksSinceAudio < Int(Self.updatesPerSecond)
        var snapshot = MeterSnapshot(
            leftPeakDBFS: Self.decibels(heldPeaks[0]),
            rightPeakDBFS: Self.decibels(heldPeaks[channelCount > 1 ? 1 : 0]),
            momentaryLUFS: analyzer?.momentaryLUFS ?? -.infinity,
            shortTermLUFS: analyzer?.shortTermLUFS ?? -.infinity,
            correlation: analyzer?.currentCorrelation ?? 0,
            isLive: live
        )
        if !live { snapshot = .silent }
        onUpdate(snapshot)
    }

    private func drainIntoScratch() -> Drain {
        lock.withLock { state -> Drain in
            var drain = Drain(
                channelCount: state.channelCount,
                sampleRate: state.sampleRate,
                resetToken: state.resetToken
            )
            var pending = state.published - state.consumed
            if pending > Self.ringFrames {
                state.consumed = state.published - Self.ringFrames
                pending = Self.ringFrames
                drain.overran = true
            }
            guard pending > 0, drain.channelCount > 0 else { return drain }

            let start = state.consumed % Self.ringFrames
            let head = min(pending, Self.ringFrames - start)
            for channel in 0..<drain.channelCount {
                let source = self.storage + channel * Self.ringFrames
                let destination = self.scratch + channel * Self.ringFrames
                destination.update(from: source + start, count: head)
                if head < pending {
                    (destination + head).update(from: source, count: pending - head)
                }
            }
            state.consumed = state.published
            drain.frames = pending
            return drain
        }
    }

    private static let decayFactor = pow(10.0, -(peakDecayDBPerSecond / updatesPerSecond) / 20.0)

    private static func decibels(_ amplitude: Double) -> Double {
        amplitude > 0 ? 20.0 * log10(amplitude) : -.infinity
    }
}
