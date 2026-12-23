import Foundation

struct BiquadCoefficients: Sendable, Equatable {
    var b0: Double
    var b1: Double
    var b2: Double
    var a1: Double
    var a2: Double
}

/// The two stages of the ITU-R BS.1770-4 K-weighting pre-filter.
///
/// The published coefficient tables only cover 48 kHz, so both stages are derived from the
/// analogue prototype and bilinear-transformed at the real rate. At 48 kHz this reproduces the
/// tabulated values to the last printed digit.
enum KWeighting {
    /// Stage 1: the +4 dB high shelf that models the head.
    static func shelf(sampleRate: Double) -> BiquadCoefficients {
        let f0 = 1681.974450955533
        let gainDB = 3.999843853973347
        let q = 0.7071752369554196

        let k = tan(.pi * f0 / sampleRate)
        let vh = pow(10.0, gainDB / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        let a0 = 1.0 + k / q + k * k

        return BiquadCoefficients(
            b0: (vh + vb * k / q + k * k) / a0,
            b1: 2.0 * (k * k - vh) / a0,
            b2: (vh - vb * k / q + k * k) / a0,
            a1: 2.0 * (k * k - 1.0) / a0,
            a2: (1.0 - k / q + k * k) / a0
        )
    }

    /// Stage 2: the RLB high-pass.
    static func highPass(sampleRate: Double) -> BiquadCoefficients {
        let f0 = 38.13547087602444
        let q = 0.5003270373238773

        let k = tan(.pi * f0 / sampleRate)
        let a0 = 1.0 + k / q + k * k

        return BiquadCoefficients(
            b0: 1.0,
            b1: -2.0,
            b2: 1.0,
            a1: 2.0 * (k * k - 1.0) / a0,
            a2: (1.0 - k / q + k * k) / a0
        )
    }
}

/// One channel's K-weighting state: two direct-form-I biquads in cascade.
///
/// Laid out the way `vDSP_deq22` wants it — two samples of history in front of each buffer — so the
/// scalar and Accelerate kernels run over exactly the same memory and the state carried between
/// blocks is handled once, here, rather than twice.
struct KWeightingChannel {
    private let kernels: any AudioKernels
    /// `b0, b1, b2, a1, a2`, in the order `AudioKernels.biquad` expects.
    private let shelfCoefficients: [Double]
    private let highPassCoefficients: [Double]
    private let maxFrames: Int

    /// The widened input. `[0]` and `[1]` are the previous block's last two samples.
    private var inputHistory: [Double]
    /// The shelf stage's output. Its two history slots double as the high-pass stage's *input*
    /// history, because the high-pass stage's input is exactly this stage's output.
    private var shelfOutput: [Double]
    /// The high-pass stage's output — the K-weighted signal.
    private var weighted: [Double]

    init(
        sampleRate: Double,
        maxFrames: Int,
        kernels: any AudioKernels = ScalarAudioKernels()
    ) {
        precondition(maxFrames > 0, "maxFrames must be positive")
        self.kernels = kernels
        self.maxFrames = maxFrames
        let shelf = KWeighting.shelf(sampleRate: sampleRate)
        let highPass = KWeighting.highPass(sampleRate: sampleRate)
        shelfCoefficients = [shelf.b0, shelf.b1, shelf.b2, shelf.a1, shelf.a2]
        highPassCoefficients = [highPass.b0, highPass.b1, highPass.b2, highPass.a1, highPass.a2]
        inputHistory = [Double](repeating: 0, count: maxFrames + 2)
        shelfOutput = [Double](repeating: 0, count: maxFrames + 2)
        weighted = [Double](repeating: 0, count: maxFrames + 2)
    }

    /// Filters `count` frames and returns the sum of the squared output. The filtered samples are
    /// kept in `weighted` and read back with `recentOutput(count:)`; nothing but the tests needs
    /// them, and the energy is what BS.1770 gates on.
    mutating func process(_ input: UnsafePointer<Float>, count: Int) -> Double {
        guard count > 0 else { return 0 }
        precondition(count <= maxFrames, "block longer than the filter was sized for")

        var energy = 0.0
        // Read into locals first: `withUnsafeMutableBufferPointer` takes exclusive access to the
        // whole filter, so the closures cannot reach back for `self.kernels` or the coefficients.
        let kernels = self.kernels
        let shelfCoefficients = self.shelfCoefficients
        let highPassCoefficients = self.highPassCoefficients
        inputHistory.withUnsafeMutableBufferPointer { x in
            shelfOutput.withUnsafeMutableBufferPointer { y in
                weighted.withUnsafeMutableBufferPointer { z in
                    shelfCoefficients.withUnsafeBufferPointer { shelf in
                        highPassCoefficients.withUnsafeBufferPointer { highPass in
                            let xp = x.baseAddress!, yp = y.baseAddress!, zp = z.baseAddress!
                            kernels.widen(input, into: xp + 2, count: count)
                            kernels.biquad(
                                xp, into: yp, coefficients: shelf.baseAddress!, count: count)
                            kernels.biquad(
                                yp, into: zp, coefficients: highPass.baseAddress!, count: count)
                            energy = kernels.sumOfSquares(zp + 2, count: count)

                            // Slide each buffer's last two samples into its history slots. Index
                            // `count` and `count + 1` are samples `n-2` and `n-1` of the block just
                            // filtered, which is what the next block needs to see.
                            xp[0] = xp[count]; xp[1] = xp[count + 1]
                            yp[0] = yp[count]; yp[1] = yp[count + 1]
                            zp[0] = zp[count]; zp[1] = zp[count + 1]
                        }
                    }
                }
            }
        }
        return energy
    }

    /// The K-weighted output of the most recent `process` call.
    func recentOutput(count: Int) -> [Double] {
        Array(weighted[2..<(2 + count)])
    }
}
