import Foundation

/// 4x oversampling true-peak detector using the polyphase FIR from ITU-R BS.1770-4,
/// Attachment 1 to Annex 2 (four phases of twelve taps).
///
/// Two deliberate departures from the letter of the Recommendation, both standard practice:
/// the 12.04 dB pre-attenuation is skipped because the maths runs in Double and cannot clip,
/// and 44.1 kHz material is oversampled 4x to 176.4 kHz rather than the 192 kHz the text asks
/// for. The published filter is itself only an example and has visible passband ripple, so
/// readings carry a few hundredths of a dB of error either way.
struct TruePeakMeter {
    static let tapsPerPhase = 12
    static let phaseCount = 4
    /// Samples of history each phase needs before the current one.
    static let historyLength = tapsPerPhase - 1

    static let phases: [[Double]] = [
        [0.0017089843750, 0.0109863281250, -0.0196533203125, 0.0332031250000,
         -0.0594482421875, 0.1373291015625, 0.9721679687500, -0.1022949218750,
         0.0476074218750, -0.0266113281250, 0.0148925781250, -0.0083007812500],
        [-0.0291748046875, 0.0292968750000, -0.0517578125000, 0.0891113281250,
         -0.1665039062500, 0.4650878906250, 0.7797851562500, -0.2003173828125,
         0.1015625000000, -0.0582275390625, 0.0330810546875, -0.0189208984375],
        [-0.0189208984375, 0.0330810546875, -0.0582275390625, 0.1015625000000,
         -0.2003173828125, 0.7797851562500, 0.4650878906250, -0.1665039062500,
         0.0891113281250, -0.0517578125000, 0.0292968750000, -0.0291748046875],
        [-0.0083007812500, 0.0148925781250, -0.0266113281250, 0.0476074218750,
         -0.1022949218750, 0.9721679687500, 0.1373291015625, -0.0594482421875,
         0.0332031250000, -0.0196533203125, 0.0109863281250, 0.0017089843750],
    ]

    /// The same taps, flattened, so one phase is a contiguous run a kernel can be handed directly.
    static let flatPhases: [Double] = phases.flatMap { $0 }

    private let channelCount: Int
    private let maxChunk: Int
    private var history: [Double]
    private var work: [Double]
    /// One phase's filtered output. Reused across the four phases: the peak is the largest
    /// magnitude over all of them, and max does not care in what order it sees them.
    private var filtered: [Double]
    private let kernels: any AudioKernels
    private(set) var peak: Double = 0

    init(channelCount: Int, maxChunkFrames: Int, kernels: any AudioKernels = ScalarAudioKernels()) {
        self.channelCount = channelCount
        self.maxChunk = maxChunkFrames
        self.kernels = kernels
        self.history = [Double](repeating: 0, count: channelCount * Self.historyLength)
        // `flush` runs `historyLength` samples through even when a chunk is shorter than that, so
        // both buffers are sized for whichever is larger.
        let span = max(maxChunkFrames, Self.historyLength)
        self.work = [Double](repeating: 0, count: Self.historyLength + span)
        self.filtered = [Double](repeating: 0, count: span)
    }

    mutating func process(_ input: UnsafePointer<Float>, count: Int, channel: Int) {
        guard count > 0 else { return }
        precondition(count <= maxChunk, "chunk longer than the meter was sized for")
        let h = Self.historyLength
        let base = channel * h

        work.withUnsafeMutableBufferPointer { w in
            history.withUnsafeBufferPointer { hist in
                let wp = w.baseAddress!
                for i in 0..<h { wp[i] = hist[base + i] }
                for i in 0..<count { wp[h + i] = Double(input[i]) }
            }
        }
        runFIR(count: count)
        work.withUnsafeBufferPointer { w in
            history.withUnsafeMutableBufferPointer { hist in
                for i in 0..<h { hist[base + i] = w[count + i] }
            }
        }
    }

    /// Pushes the trailing zeros the FIR needs so the last real samples are fully interpolated.
    mutating func flush(channel: Int) {
        let h = Self.historyLength
        let base = channel * h
        work.withUnsafeMutableBufferPointer { w in
            history.withUnsafeMutableBufferPointer { hist in
                let wp = w.baseAddress!
                for i in 0..<h { wp[i] = hist[base + i]; hist[base + i] = 0 }
                for i in 0..<h { wp[h + i] = 0 }
            }
        }
        runFIR(count: h)
    }

    private mutating func runFIR(count: Int) {
        guard count > 0 else { return }
        var best = peak
        // Read into a local first: `withUnsafeMutableBufferPointer` takes exclusive access to the
        // whole meter, so the closure cannot reach back for `self.kernels`.
        let kernels = self.kernels
        Self.flatPhases.withUnsafeBufferPointer { taps in
            work.withUnsafeBufferPointer { w in
                filtered.withUnsafeMutableBufferPointer { out in
                    for phase in 0..<Self.phaseCount {
                        kernels.correlate(
                            w.baseAddress!,
                            filter: taps.baseAddress! + phase * Self.tapsPerPhase,
                            tapCount: Self.tapsPerPhase,
                            into: out.baseAddress!,
                            count: count
                        )
                        let m = kernels.maximumMagnitude(out.baseAddress!, count: count)
                        if m > best { best = m }
                    }
                }
            }
        }
        peak = best
    }
}
