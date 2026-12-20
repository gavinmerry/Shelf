/// Min/max pairs per channel, one pair per bucket of `framesPerBucket` frames.
public struct WaveformPeaks: Sendable, Equatable {
    public let channelCount: Int
    public let framesPerBucket: Int
    /// `minimums[channel][bucket]`.
    public let minimums: [[Float]]
    /// `maximums[channel][bucket]`.
    public let maximums: [[Float]]

    public var bucketCount: Int { minimums.first?.count ?? 0 }

    public init(channelCount: Int, framesPerBucket: Int, minimums: [[Float]], maximums: [[Float]]) {
        self.channelCount = channelCount
        self.framesPerBucket = framesPerBucket
        self.minimums = minimums
        self.maximums = maximums
    }
}

/// Builds roughly `targetBuckets` min/max buckets without knowing the length up front:
/// when the bucket index would run past the target, adjacent buckets are merged and the
/// bucket width doubles. Bucket boundaries are absolute frame positions, so the result does
/// not depend on how the caller split its blocks.
struct WaveformPeakCollector {
    let channelCount: Int
    let targetBuckets: Int
    private(set) var framesPerBucket: Int
    private(set) var bucketCount: Int = 0
    private var mins: [Float]
    private var maxs: [Float]

    init(channelCount: Int, targetBuckets: Int, expectedFrameCount: Int?) {
        precondition(targetBuckets > 0, "targetBuckets must be positive")
        self.channelCount = channelCount
        self.targetBuckets = targetBuckets
        if let expected = expectedFrameCount, expected > 0 {
            self.framesPerBucket = max(1, (expected + targetBuckets - 1) / targetBuckets)
        } else {
            self.framesPerBucket = 1
        }
        self.mins = [Float](repeating: .infinity, count: channelCount * targetBuckets)
        self.maxs = [Float](repeating: -.infinity, count: channelCount * targetBuckets)
    }

    mutating func add(_ input: UnsafePointer<Float>, count: Int, channel: Int, startFrame: Int) {
        guard count > 0 else { return }
        var i = 0
        while i < count {
            let frame = startFrame + i
            var bucket = frame / framesPerBucket
            while bucket >= targetBuckets {
                compact()
                bucket = frame / framesPerBucket
            }
            let bucketEndFrame = (bucket + 1) * framesPerBucket
            let end = min(count, bucketEndFrame - startFrame)

            var lo = Float.infinity
            var hi = -Float.infinity
            for j in i..<end {
                let v = input[j]
                if v < lo { lo = v }
                if v > hi { hi = v }
            }
            let index = channel * targetBuckets + bucket
            if lo < mins[index] { mins[index] = lo }
            if hi > maxs[index] { maxs[index] = hi }
            if bucket + 1 > bucketCount { bucketCount = bucket + 1 }
            i = end
        }
    }

    private mutating func compact() {
        let merged = (targetBuckets + 1) / 2
        mins.withUnsafeMutableBufferPointer { m in
            maxs.withUnsafeMutableBufferPointer { x in
                for c in 0..<channelCount {
                    let base = c * targetBuckets
                    for k in 0..<merged {
                        let a = base + 2 * k
                        let b = a + 1
                        let lo = b < base + targetBuckets ? min(m[a], m[b]) : m[a]
                        let hi = b < base + targetBuckets ? max(x[a], x[b]) : x[a]
                        m[base + k] = lo
                        x[base + k] = hi
                    }
                    for k in merged..<targetBuckets {
                        m[base + k] = .infinity
                        x[base + k] = -.infinity
                    }
                }
            }
        }
        framesPerBucket *= 2
        bucketCount = (bucketCount + 1) / 2
    }

    func finish() -> WaveformPeaks {
        var outMin: [[Float]] = []
        var outMax: [[Float]] = []
        outMin.reserveCapacity(channelCount)
        outMax.reserveCapacity(channelCount)
        for c in 0..<channelCount {
            let base = c * targetBuckets
            var lo = [Float](repeating: 0, count: bucketCount)
            var hi = [Float](repeating: 0, count: bucketCount)
            for k in 0..<bucketCount {
                let a = mins[base + k]
                let b = maxs[base + k]
                lo[k] = a.isFinite ? a : 0
                hi[k] = b.isFinite ? b : 0
            }
            outMin.append(lo)
            outMax.append(hi)
        }
        return WaveformPeaks(
            channelCount: channelCount,
            framesPerBucket: framesPerBucket,
            minimums: outMin,
            maximums: outMax
        )
    }
}
