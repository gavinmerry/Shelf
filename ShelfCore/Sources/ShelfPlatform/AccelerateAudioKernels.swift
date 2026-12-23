import Accelerate
import Foundation
import ShelfCore

/// `AudioKernels` on vDSP. Darwin-only, which is why it lives here and not beside the maths it
/// speeds up (DESIGN.md §2).
///
/// Every routine below is the direct vDSP equivalent of the scalar loop it replaces — same
/// arithmetic, same order of taps, same memory layout — so the two differ only in how the
/// floating-point adds are associated. `AccelerateParityTests` holds them to that.
public struct AccelerateAudioKernels: AudioKernels {
    /// Below this many samples the call overhead costs more than the vectorisation saves, and the
    /// scalar loop is used instead. Only `extremes` needs it: it runs once per waveform bucket, and
    /// a short file (or the one-bucket playback meter) can make a bucket a handful of samples wide.
    /// Safe to switch on, because min and max are exact either way.
    static let vectorThreshold = 16

    private let scalar = ScalarAudioKernels()

    public init() {}

    public func extremes(
        _ input: UnsafePointer<Float>,
        count: Int
    ) -> (minimum: Float, maximum: Float) {
        guard count >= Self.vectorThreshold else { return scalar.extremes(input, count: count) }
        var minimum: Float = 0
        var maximum: Float = 0
        vDSP_minv(input, 1, &minimum, vDSP_Length(count))
        vDSP_maxv(input, 1, &maximum, vDSP_Length(count))
        return (minimum, maximum)
    }

    public func maximumMagnitude(_ input: UnsafePointer<Float>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var result: Float = 0
        vDSP_maxmgv(input, 1, &result, vDSP_Length(count))
        return result
    }

    public func maximumMagnitude(_ input: UnsafePointer<Double>, count: Int) -> Double {
        guard count > 0 else { return 0 }
        var result = 0.0
        vDSP_maxmgvD(input, 1, &result, vDSP_Length(count))
        return result
    }

    public func widen(
        _ input: UnsafePointer<Float>,
        into output: UnsafeMutablePointer<Double>,
        count: Int
    ) {
        guard count > 0 else { return }
        vDSP_vspdp(input, 1, output, 1, vDSP_Length(count))
    }

    /// `vDSP_deq22D` is this protocol's `biquad` exactly: it reads two samples of history from the
    /// front of both buffers and writes outputs from index 2 on, with coefficients in the order
    /// `b0, b1, b2, a1, a2`. The layout in `AudioKernels.biquad` was chosen to match it, so there
    /// is no shuffling here and no second copy of the filter state.
    public func biquad(
        _ input: UnsafePointer<Double>,
        into output: UnsafeMutablePointer<Double>,
        coefficients: UnsafePointer<Double>,
        count: Int
    ) {
        guard count > 0 else { return }
        vDSP_deq22D(input, 1, coefficients, output, 1, vDSP_Length(count))
    }

    public func sumOfSquares(_ input: UnsafePointer<Double>, count: Int) -> Double {
        guard count > 0 else { return 0 }
        var result = 0.0
        vDSP_svesqD(input, 1, &result, vDSP_Length(count))
        return result
    }

    /// `vDSP_convD` with a positive filter stride is correlation — `C[n] = sum(A[n+p] · F[p])` —
    /// which is what the BS.1770 polyphase taps want, so the filter is passed forwards.
    public func correlate(
        _ input: UnsafePointer<Double>,
        filter: UnsafePointer<Double>,
        tapCount: Int,
        into output: UnsafeMutablePointer<Double>,
        count: Int
    ) {
        guard count > 0 else { return }
        vDSP_convD(input, 1, filter, 1, output, 1, vDSP_Length(count), vDSP_Length(tapCount))
    }
}
