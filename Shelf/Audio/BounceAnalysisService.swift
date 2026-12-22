import AVFoundation
import Foundation

/// Counting semaphore for the analysis queue. Waiting is not itself cancellable; a cancelled task
/// is caught by the `Task.checkCancellation()` that follows `acquire()`, and queue waits are short
/// because analysis runs at roughly a thousand times realtime.
private actor AnalysisPermits {
    private let limit: Int
    private var inUse = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func acquire() async {
        if inUse < limit {
            inUse += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// The permit is handed straight to the next waiter rather than returned to the pool, so
    /// `inUse` only drops when nobody is queued.
    func release() {
        if waiters.isEmpty {
            inUse = max(0, inUse - 1)
        } else {
            waiters.removeFirst().resume()
        }
    }

    nonisolated func releaseSoon() {
        Task { await release() }
    }
}

/// Runs bounce analysis off the main actor with a bounded number of files in flight.
///
/// Callers may fire as many `analyze` calls as they like — a whole library's worth — and only
/// `maxConcurrent` of them will be decoding at any moment. Cancelling the calling task cancels the
/// decode between blocks.
struct BounceAnalysisService: Sendable {
    static let defaultConcurrency = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))

    static let shared = BounceAnalysisService()

    private let permits: AnalysisPermits

    init(maxConcurrent: Int = defaultConcurrency) {
        self.permits = AnalysisPermits(limit: maxConcurrent)
    }

    func analyze(
        _ url: URL,
        peakBuckets: Int = 2_000,
        blockFrames: AVAudioFrameCount = AudioFileDecoder.defaultBlockFrames
    ) async throws -> BounceAnalysis {
        await permits.acquire()
        defer { permits.releaseSoon() }
        try Task.checkCancellation()

        let work = Task.detached(priority: .utility) {
            try BounceAnalyzer.analyze(url, peakBuckets: peakBuckets, blockFrames: blockFrames)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// Analyses a batch, preserving input order. One unreadable bounce does not fail the rest.
    func analyze(
        _ urls: [URL],
        peakBuckets: Int = 2_000
    ) async -> [(url: URL, result: Result<BounceAnalysis, any Error>)] {
        await withTaskGroup(of: (Int, URL, Result<BounceAnalysis, any Error>).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    do {
                        return (index, url, .success(try await analyze(url, peakBuckets: peakBuckets)))
                    } catch {
                        return (index, url, .failure(error))
                    }
                }
            }
            var collected: [(Int, URL, Result<BounceAnalysis, any Error>)] = []
            collected.reserveCapacity(urls.count)
            for await item in group { collected.append(item) }
            return collected
                .sorted { $0.0 < $1.0 }
                .map { (url: $0.1, result: $0.2) }
        }
    }
}
