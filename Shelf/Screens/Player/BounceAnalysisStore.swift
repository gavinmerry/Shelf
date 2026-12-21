import Foundation
import Observation
import ShelfCore

/// One analysed bounce: the loudness figures and the waveform the views draw.
///
/// A reference type so that comparing it — which SwiftUI does on every position tick — never walks
/// the peak arrays inside `BounceAnalysis`.
final class AnalyzedBounce: Sendable, Identifiable {
    let url: URL
    let analysis: BounceAnalysis
    let envelope: WaveformEnvelope

    var id: URL { url }
    var loudness: LoudnessResult { analysis.loudness }
    var duration: TimeInterval { analysis.properties.duration }

    init(analysis: BounceAnalysis) {
        self.url = analysis.url
        self.analysis = analysis
        self.envelope = WaveformEnvelope(
            peaks: analysis.peaks,
            duration: analysis.properties.duration)
    }
}

extension AnalyzedBounce: Equatable {
    static func == (lhs: AnalyzedBounce, rhs: AnalyzedBounce) -> Bool { lhs === rhs }
}

/// What the player and the bounces panel show for the bounce in hand.
enum BounceAnalysisState: Equatable {
    /// No bounce chosen.
    case idle
    /// Being measured in the background. Analysis is not instant the first time a file is seen.
    case analysing
    case ready(AnalyzedBounce)
    case failed(String)

    var analyzed: AnalyzedBounce? {
        if case let .ready(analyzed) = self { return analyzed }
        return nil
    }
}

/// Decodes and measures bounces once each, off the main actor, and remembers the result for the
/// session.
///
/// It owns no DSP: `BounceAnalysisService` does the work on a utility queue with bounded
/// concurrency, and `ShelfCore` does the maths. This is only the cache and the UI state around it.
@MainActor
@Observable
final class BounceAnalysisStore {
    private(set) var states: [URL: BounceAnalysisState] = [:]

    @ObservationIgnored private let service: BounceAnalysisService
    @ObservationIgnored private let runsAnalysis: Bool
    @ObservationIgnored private var tasks: [URL: Task<Void, Never>] = [:]

    /// `runsAnalysis: false` is for previews and tests: the states are then set by hand with
    /// `setState(_:for:)` and nothing ever touches the disk.
    init(service: BounceAnalysisService = .shared, runsAnalysis: Bool = true) {
        self.service = service
        self.runsAnalysis = runsAnalysis
    }

    func state(for url: URL?) -> BounceAnalysisState {
        guard let url else { return .idle }
        // A URL the store has never seen is idle, not measuring. Defaulting to `.analysing`
        // showed a spinner that nothing could ever resolve, and hid the fact that analysis had
        // not been started at all — the UI looked busy while doing nothing.
        return states[url] ?? .idle
    }

    func analyzed(_ url: URL?) -> AnalyzedBounce? {
        guard let url else { return nil }
        return states[url]?.analyzed
    }

    /// Starts analysis unless it is already running or already done. Safe to call from `.task`
    /// on every appearance.
    func analyse(_ url: URL) {
        guard runsAnalysis else { return }
        if case .ready = states[url] { return }
        guard tasks[url] == nil else { return }

        states[url] = .analysing
        tasks[url] = Task { @MainActor [weak self, service] in
            let outcome: BounceAnalysisState?
            do {
                outcome = .ready(AnalyzedBounce(analysis: try await service.analyze(url)))
            } catch is CancellationError {
                outcome = nil
            } catch {
                outcome = .failed(
                    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            guard let self else { return }
            states[url] = outcome
            tasks[url] = nil
        }
    }

    /// Drops a cached result so the next `analyse` re-reads the file — for when a bounce is
    /// re-exported under the same name.
    func forget(_ url: URL) {
        tasks[url]?.cancel()
        tasks[url] = nil
        states[url] = nil
    }

    /// For a caller that already holds a finished analysis.
    func insert(_ analysis: BounceAnalysis) {
        states[analysis.url] = .ready(AnalyzedBounce(analysis: analysis))
    }

    /// Previews and tests drive the UI through this.
    func setState(_ state: BounceAnalysisState?, for url: URL) {
        states[url] = state
    }

    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }
}
