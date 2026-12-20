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
struct KWeightingChannel {
    private let shelf: BiquadCoefficients
    private let highPass: BiquadCoefficients

    private var sx1 = 0.0, sx2 = 0.0, sy1 = 0.0, sy2 = 0.0
    private var hx1 = 0.0, hx2 = 0.0, hy1 = 0.0, hy2 = 0.0

    init(sampleRate: Double) {
        shelf = KWeighting.shelf(sampleRate: sampleRate)
        highPass = KWeighting.highPass(sampleRate: sampleRate)
    }

    /// Filters `count` frames and returns the sum of the squared output, accumulated in input order.
    mutating func process(
        _ input: UnsafePointer<Float>,
        into output: UnsafeMutablePointer<Double>,
        count: Int
    ) -> Double {
        let sb0 = shelf.b0, sb1 = shelf.b1, sb2 = shelf.b2, sa1 = shelf.a1, sa2 = shelf.a2
        let hb1 = highPass.b1, ha1 = highPass.a1, ha2 = highPass.a2

        var x1 = sx1, x2 = sx2, y1 = sy1, y2 = sy2
        var u1 = hx1, u2 = hx2, v1 = hy1, v2 = hy2
        var energy = 0.0

        for i in 0..<count {
            let x = Double(input[i])
            let y = sb0 * x + sb1 * x1 + sb2 * x2 - sa1 * y1 - sa2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y

            let v = y + hb1 * u1 + u2 - ha1 * v1 - ha2 * v2
            u2 = u1; u1 = y; v2 = v1; v1 = v

            output[i] = v
            energy += v * v
        }

        sx1 = x1; sx2 = x2; sy1 = y1; sy2 = y2
        hx1 = u1; hx2 = u2; hy1 = v1; hy2 = v2
        return energy
    }
}
