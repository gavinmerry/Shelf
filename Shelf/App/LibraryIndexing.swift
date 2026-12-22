import Foundation
import ShelfCore

/// How the app drives a library scan.
///
/// The types below mirror `ShelfCore.LibraryIndexer` rather than re-using its nested types on
/// purpose: the seam lets the UI be built, previewed and tested against a stub, and keeps a
/// change to the indexer's shape from rippling through every screen.
protocol LibraryIndexing: Sendable {
    @discardableResult
    func refresh(
        roots: [URL],
        options: LibraryIndexOptions,
        progress: @Sendable @escaping (LibraryIndexProgress) -> Void
    ) async throws -> LibraryIndexSummary

    func refreshProject(at folder: URL, options: LibraryIndexOptions) async throws
}

struct LibraryIndexOptions: Sendable {
    var userLibraryRoot: URL?
    var excludesPackLibraries: Bool = true
    var parsesBackups: Bool = false
    var maxConcurrentParses: Int = 4

    init() {}
}

struct LibraryIndexProgress: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case scanning
        case parsing
        case saving
        /// Measuring the bounces whose size or modification time changed (DESIGN.md 4.9).
        case analysingBounces
        case finished
    }

    var phase: Phase = .scanning
    var projectsFound: Int = 0
    var setsParsed: Int = 0
    var setsTotal: Int = 0
    var bouncesAnalysed: Int = 0
    var bouncesTotal: Int = 0
    var currentName: String?
    var fractionComplete: Double?

    init() {}
}

struct LibraryIndexFailure: Sendable, Identifiable, Hashable {
    let id = UUID()
    var path: String?
    var message: String

    var displayName: String {
        guard let path else { return "Library scan" }
        return (path as NSString).lastPathComponent
    }
}

struct LibraryIndexSummary: Sendable, Equatable {
    var projectsIndexed: Int = 0
    var setsParsed: Int = 0
    var setsFromCache: Int = 0
    var projectsWithMissingSamples: Int = 0
    var missingSampleCount: Int = 0
    var bouncesAnalysed: Int = 0
    var bouncesSkipped: Int = 0
    var bouncesFailed: Int = 0
    var duration: TimeInterval = 0
    var failures: [LibraryIndexFailure] = []

    init() {}
}

// MARK: - Stub

/// Stands in for the real indexer in previews, and while `ShelfCore.LibraryIndexer` is still
/// being written. It reports progress and then does nothing, so a preview never touches disk.
final class StubLibraryIndexer: LibraryIndexing {
    private let steps: Int
    private let stepDelay: Duration
    private let failures: [LibraryIndexFailure]

    init(steps: Int = 0, stepDelay: Duration = .milliseconds(40), failures: [LibraryIndexFailure] = []) {
        self.steps = steps
        self.stepDelay = stepDelay
        self.failures = failures
    }

    @discardableResult
    func refresh(
        roots: [URL],
        options: LibraryIndexOptions,
        progress: @Sendable @escaping (LibraryIndexProgress) -> Void
    ) async throws -> LibraryIndexSummary {
        var update = LibraryIndexProgress()
        update.phase = .scanning
        progress(update)

        for step in 0..<steps {
            try await Task.sleep(for: stepDelay)
            try Task.checkCancellation()
            update.phase = .parsing
            update.projectsFound = steps
            update.setsTotal = steps
            update.setsParsed = step + 1
            update.fractionComplete = Double(step + 1) / Double(steps)
            progress(update)
        }

        update.phase = .finished
        update.fractionComplete = 1
        progress(update)

        var summary = LibraryIndexSummary()
        summary.projectsIndexed = steps
        summary.setsParsed = steps
        summary.failures = failures
        return summary
    }

    func refreshProject(at folder: URL, options: LibraryIndexOptions) async throws {}
}
