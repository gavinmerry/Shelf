import Foundation

/// Single-pass loudness, true-peak, correlation and waveform analysis.
///
/// Portable: it never opens a file and imports nothing but Foundation. The caller decodes audio
/// and pushes deinterleaved Float32 blocks of any size; everything is buffered into fixed 100 ms
/// chunks internally, so the numbers do not depend on how the caller split its blocks.
public final class LoudnessAnalyzer {
    /// 400 ms gating block = four 100 ms sub-blocks, stepped one sub-block for 75% overlap.
    static let subBlocksPerGatingBlock = 4
    /// 3 s short-term window.
    static let subBlocksPerShortTermWindow = 30
    /// LRA steps its 3 s windows by 1 s (2/3 overlap), matching EBU Tech 3342 and libebur128.
    static let shortTermStepForRange = 10

    public let format: AudioFormat
    public let peakBuckets: Int

    private let channelCount: Int
    private let subBlockFrames: Int
    private let weights: [Double]
    private let kernels: any AudioKernels

    private var stage: [Float]
    private var stageCount = 0

    private var filterStates: [KWeightingChannel]

    private var truePeakMeter: TruePeakMeter
    private var samplePeak: Double = 0

    private var sumLL: Double = 0
    private var sumRR: Double = 0
    private var sumLR: Double = 0

    private var subBlockEnergies: [Double] = []
    private var peaks: WaveformPeakCollector
    private var totalFrames = 0
    private var finished = false

    /// `expectedFrameCount` is only a hint for the waveform bucket width. Getting it wrong costs
    /// resolution, never correctness: a longer file merges buckets as it goes.
    ///
    /// `kernels` is the arithmetic seam from `AudioKernels`. The default is the portable scalar
    /// path; a Darwin caller passes `AccelerateAudioKernels()` from `ShelfPlatform`, which is
    /// roughly an order of magnitude faster in Debug and makes no measurable difference to the
    /// numbers (`AccelerateParityTests`).
    public init(
        format: AudioFormat,
        peakBuckets: Int = 2000,
        expectedFrameCount: Int? = nil,
        kernels: any AudioKernels = ScalarAudioKernels()
    ) {
        precondition(peakBuckets > 0, "peakBuckets must be positive")
        let channelCount = format.channelCount
        let subBlockFrames = max(1, Int((format.sampleRate / 10.0).rounded()))
        self.format = format
        self.peakBuckets = peakBuckets
        self.channelCount = channelCount
        self.subBlockFrames = subBlockFrames
        self.weights = format.channelRoles.map(\.loudnessWeight)
        self.kernels = kernels
        self.stage = [Float](repeating: 0, count: channelCount * subBlockFrames)
        self.filterStates = (0..<channelCount).map { _ in
            KWeightingChannel(
                sampleRate: format.sampleRate, maxFrames: subBlockFrames, kernels: kernels)
        }
        self.truePeakMeter = TruePeakMeter(
            channelCount: channelCount, maxChunkFrames: subBlockFrames, kernels: kernels)
        self.peaks = WaveformPeakCollector(
            channelCount: channelCount,
            targetBuckets: peakBuckets,
            expectedFrameCount: expectedFrameCount,
            kernels: kernels
        )
        if let expected = expectedFrameCount, expected > 0 {
            self.subBlockEnergies.reserveCapacity(expected / subBlockFrames + 1)
        }
    }

    public var frameCountProcessed: Int { totalFrames }

    /// Feeds one deinterleaved block. `channels` must hold `format.channelCount` buffers of at
    /// least `frameCount` frames each.
    public func append(_ channels: [UnsafeBufferPointer<Float>], frameCount: Int) {
        precondition(!finished, "append after finish()")
        guard frameCount > 0 else { return }
        precondition(channels.count >= channelCount, "fewer channel buffers than the format declares")
        for c in 0..<channelCount {
            precondition(channels[c].count >= frameCount, "channel buffer shorter than frameCount")
        }

        var offset = 0
        while offset < frameCount {
            let n = min(subBlockFrames - stageCount, frameCount - offset)
            stage.withUnsafeMutableBufferPointer { dst in
                let base = dst.baseAddress!
                for c in 0..<channelCount {
                    let src = channels[c].baseAddress! + offset
                    (base + c * subBlockFrames + stageCount).update(from: src, count: n)
                }
            }
            stageCount += n
            offset += n
            if stageCount == subBlockFrames {
                processStage(complete: true)
                stageCount = 0
            }
        }
    }

    /// Convenience for tests and simple callers.
    public func append(_ channels: [[Float]]) {
        guard let frameCount = channels.first?.count, frameCount > 0 else { return }
        var flat = [Float]()
        flat.reserveCapacity(frameCount * channels.count)
        for channel in channels {
            precondition(channel.count == frameCount, "channels must be the same length")
            flat.append(contentsOf: channel)
        }
        flat.withUnsafeBufferPointer { buffer in
            let views = (0..<channels.count).map { c in
                UnsafeBufferPointer(rebasing: buffer[(c * frameCount)..<((c + 1) * frameCount)])
            }
            append(views, frameCount: frameCount)
        }
    }

    public func finish() -> (LoudnessResult, WaveformPeaks) {
        precondition(!finished, "finish() called twice")
        if stageCount > 0 {
            // A trailing partial 100 ms chunk still counts for peaks and correlation, but
            // BS.1770 discards an incomplete gating block, so it emits no sub-block energy.
            processStage(complete: false)
            stageCount = 0
        }
        for c in 0..<channelCount { truePeakMeter.flush(channel: c) }
        finished = true

        let gatingBlocks = gatingBlockEnergies()
        let shortTerm = shortTermWindowEnergies(step: 1)

        let result = LoudnessResult(
            integratedLUFS: LoudnessGating.integratedLoudness(blockEnergies: gatingBlocks),
            shortTermMaxLUFS: maxLoudness(shortTerm),
            momentaryMaxLUFS: maxLoudness(gatingBlocks),
            loudnessRange: LoudnessGating.loudnessRange(
                shortTermEnergies: shortTermWindowEnergies(step: Self.shortTermStepForRange)
            ),
            truePeakDBTP: Self.decibels(max(samplePeak, truePeakMeter.peak)),
            samplePeakDBFS: Self.decibels(samplePeak),
            correlation: currentCorrelation,
            frameCount: totalFrames,
            durationSeconds: Double(totalFrames) / format.sampleRate
        )
        return (result, peaks.finish())
    }

    // MARK: - Live metering

    /// Loudness of the most recent complete 400 ms, for the playback meters.
    public var momentaryLUFS: Double {
        trailingWindowLoudness(subBlocks: Self.subBlocksPerGatingBlock)
    }

    /// Loudness of the most recent complete 3 s, for the playback meters.
    public var shortTermLUFS: Double {
        trailingWindowLoudness(subBlocks: Self.subBlocksPerShortTermWindow)
    }

    public var currentCorrelation: Double {
        guard channelCount >= 2 else { return 1.0 }
        let denominator = (sumLL * sumRR).squareRoot()
        guard denominator > 0 else { return 0 }
        return min(1.0, max(-1.0, sumLR / denominator))
    }

    // MARK: - Internals

    private static func decibels(_ amplitude: Double) -> Double {
        amplitude > 0 ? 20.0 * log10(amplitude) : -.infinity
    }

    private func maxLoudness(_ energies: [Double]) -> Double {
        var best = -Double.infinity
        for e in energies {
            let l = LoudnessGating.loudness(meanSquare: e)
            if l > best { best = l }
        }
        return best
    }

    private func trailingWindowLoudness(subBlocks: Int) -> Double {
        guard subBlockEnergies.count >= subBlocks else { return -.infinity }
        var sum = 0.0
        for k in (subBlockEnergies.count - subBlocks)..<subBlockEnergies.count {
            sum += subBlockEnergies[k]
        }
        return LoudnessGating.loudness(meanSquare: sum / Double(subBlocks * subBlockFrames))
    }

    private func gatingBlockEnergies() -> [Double] {
        windowEnergies(subBlocks: Self.subBlocksPerGatingBlock, step: 1)
    }

    private func shortTermWindowEnergies(step: Int) -> [Double] {
        windowEnergies(subBlocks: Self.subBlocksPerShortTermWindow, step: step)
    }

    private func windowEnergies(subBlocks: Int, step: Int) -> [Double] {
        let count = subBlockEnergies.count
        guard count >= subBlocks else { return [] }
        let denominator = Double(subBlocks * subBlockFrames)
        var out = [Double]()
        out.reserveCapacity((count - subBlocks) / step + 1)
        var j = 0
        while j <= count - subBlocks {
            var sum = 0.0
            for k in 0..<subBlocks { sum += subBlockEnergies[j + k] }
            out.append(sum / denominator)
            j += step
        }
        return out
    }

    private func processStage(complete: Bool) {
        let n = stageCount
        guard n > 0 else { return }
        let startFrame = totalFrames
        var weightedEnergy = 0.0

        stage.withUnsafeBufferPointer { staged in
            let base = staged.baseAddress!
            for c in 0..<channelCount {
                let source = base + c * subBlockFrames

                peaks.add(source, count: n, channel: c, startFrame: startFrame)

                let blockPeak = Double(kernels.maximumMagnitude(source, count: n))
                if blockPeak > samplePeak { samplePeak = blockPeak }

                truePeakMeter.process(source, count: n, channel: c)

                weightedEnergy += weights[c] * filterStates[c].process(source, count: n)
            }

            if channelCount >= 2 {
                let left = base
                let right = base + subBlockFrames
                var ll = 0.0, rr = 0.0, lr = 0.0
                for i in 0..<n {
                    let a = Double(left[i])
                    let b = Double(right[i])
                    ll += a * a
                    rr += b * b
                    lr += a * b
                }
                sumLL += ll
                sumRR += rr
                sumLR += lr
            }
        }

        if complete { subBlockEnergies.append(weightedEnergy) }
        totalFrames += n
    }
}
