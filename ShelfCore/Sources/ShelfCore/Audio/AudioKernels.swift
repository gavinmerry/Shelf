/// The sample-rate inner loops of the measurement chain, behind a protocol so they can be swapped
/// for vectorised ones.
///
/// Accelerate is Darwin-only and `ShelfCore` is deliberately portable (DESIGN.md §2), so the only
/// implementation the package itself can offer is `ScalarAudioKernels` below. `ShelfPlatform`
/// supplies `AccelerateAudioKernels`; the app injects it when it builds an analyzer.
///
/// Only the arithmetic is behind this seam. Every piece of filter state — the biquad histories, the
/// true-peak overlap, the bucket widths — stays in one implementation in `ShelfCore`, so the two
/// paths cannot disagree about anything but rounding. That is deliberate: getting the state carried
/// between buffers wrong is the failure `BlockSizeInvarianceTests` exists to catch, and duplicating
/// it is how that happens.
///
/// **The scalar implementation is the oracle.** It is not dead code once the vectorised path works:
/// the suite pins real BS.1770 values against it, and `AccelerateParityTests` diffs the two on the
/// same input rather than trusting the fast one.
public protocol AudioKernels: Sendable {
    /// Smallest and largest signed value in `input[0..<count]`. `count` must be positive.
    func extremes(_ input: UnsafePointer<Float>, count: Int) -> (minimum: Float, maximum: Float)

    /// Largest `abs(value)` in `input[0..<count]`, or 0 when `count` is 0.
    func maximumMagnitude(_ input: UnsafePointer<Float>, count: Int) -> Float

    /// Largest `abs(value)` in `input[0..<count]`, or 0 when `count` is 0.
    func maximumMagnitude(_ input: UnsafePointer<Double>, count: Int) -> Double

    /// Widens `count` `Float`s into `output`. Lossless, so both implementations agree exactly.
    func widen(_ input: UnsafePointer<Float>, into output: UnsafeMutablePointer<Double>, count: Int)

    /// One direct-form-I biquad, in `vDSP_deq22`'s layout: `input` and `output` each hold `count + 2`
    /// values, where index 0 and 1 are the two samples of history and index `2 + n` is sample `n`.
    /// `output[0]` and `output[1]` must hold the previous two outputs on entry.
    ///
    /// `coefficients` is five values — `b0, b1, b2, a1, a2` — and the recurrence is
    /// `y[n] = b0·x[n] + b1·x[n-1] + b2·x[n-2] − a1·y[n-1] − a2·y[n-2]`.
    func biquad(
        _ input: UnsafePointer<Double>,
        into output: UnsafeMutablePointer<Double>,
        coefficients: UnsafePointer<Double>,
        count: Int
    )

    /// `sum(input[i] * input[i])` over `0..<count`.
    func sumOfSquares(_ input: UnsafePointer<Double>, count: Int) -> Double

    /// `output[n] = sum(input[n + p] * filter[p])` for `p` in `0..<tapCount`, `n` in `0..<count`.
    /// `input` must therefore hold at least `count + tapCount - 1` values.
    ///
    /// Correlation, not convolution: the filter is read forwards. The BS.1770 polyphase taps are
    /// listed in the order the Recommendation applies them, so there is nothing to reverse.
    func correlate(
        _ input: UnsafePointer<Double>,
        filter: UnsafePointer<Double>,
        tapCount: Int,
        into output: UnsafeMutablePointer<Double>,
        count: Int
    )
}

/// Plain Swift loops. The reference against which anything vectorised is measured, and the only
/// path available on a platform without Accelerate.
public struct ScalarAudioKernels: AudioKernels {
    public init() {}

    public func extremes(
        _ input: UnsafePointer<Float>,
        count: Int
    ) -> (minimum: Float, maximum: Float) {
        var lo = Float.infinity
        var hi = -Float.infinity
        for i in 0..<count {
            let v = input[i]
            if v < lo { lo = v }
            if v > hi { hi = v }
        }
        return (lo, hi)
    }

    public func maximumMagnitude(_ input: UnsafePointer<Float>, count: Int) -> Float {
        var best: Float = 0
        for i in 0..<count {
            let magnitude = abs(input[i])
            if magnitude > best { best = magnitude }
        }
        return best
    }

    public func maximumMagnitude(_ input: UnsafePointer<Double>, count: Int) -> Double {
        var best = 0.0
        for i in 0..<count {
            let magnitude = abs(input[i])
            if magnitude > best { best = magnitude }
        }
        return best
    }

    public func widen(
        _ input: UnsafePointer<Float>,
        into output: UnsafeMutablePointer<Double>,
        count: Int
    ) {
        for i in 0..<count { output[i] = Double(input[i]) }
    }

    public func biquad(
        _ input: UnsafePointer<Double>,
        into output: UnsafeMutablePointer<Double>,
        coefficients: UnsafePointer<Double>,
        count: Int
    ) {
        let b0 = coefficients[0], b1 = coefficients[1], b2 = coefficients[2]
        let a1 = coefficients[3], a2 = coefficients[4]
        for n in 2..<(count + 2) {
            output[n] = b0 * input[n] + b1 * input[n - 1] + b2 * input[n - 2]
                - a1 * output[n - 1] - a2 * output[n - 2]
        }
    }

    public func sumOfSquares(_ input: UnsafePointer<Double>, count: Int) -> Double {
        var total = 0.0
        for i in 0..<count { total += input[i] * input[i] }
        return total
    }

    public func correlate(
        _ input: UnsafePointer<Double>,
        filter: UnsafePointer<Double>,
        tapCount: Int,
        into output: UnsafeMutablePointer<Double>,
        count: Int
    ) {
        for n in 0..<count {
            var sum = 0.0
            for p in 0..<tapCount { sum += input[n + p] * filter[p] }
            output[n] = sum
        }
    }
}
