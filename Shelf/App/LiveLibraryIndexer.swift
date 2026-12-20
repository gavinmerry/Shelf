import Foundation
import ShelfCore

/// The one place the app binds `LibraryIndexing` to `ShelfCore.LibraryIndexer`.
enum LibraryIndexerFactory {
    @MainActor
    static func make(database: ShelfDatabase) -> any LibraryIndexing {
        LiveLibraryIndexer(database: database)
    }
}

/// Forwards to `ShelfCore.LibraryIndexer`, translating the app's option, progress and summary
/// types. `LibraryIndexer` takes its options at init, so one is built per run: it holds nothing
/// but a database handle, and this way a change in Settings takes effect on the next scan.
actor LiveLibraryIndexer: LibraryIndexing {
    private let database: ShelfDatabase

    init(database: ShelfDatabase) {
        self.database = database
    }

    @discardableResult
    func refresh(
        roots: [URL],
        options: LibraryIndexOptions,
        progress: @Sendable @escaping (LibraryIndexProgress) -> Void
    ) async throws -> LibraryIndexSummary {
        let indexer = LibraryIndexer(database: database, options: Self.map(options))
        let summary = try await indexer.refresh(roots: roots) { update in
            progress(Self.map(update))
        }
        return Self.map(summary)
    }

    func refreshProject(at folder: URL, options: LibraryIndexOptions) async throws {
        let indexer = LibraryIndexer(database: database, options: Self.map(options))
        try await indexer.refreshProject(at: folder)
    }

    // MARK: - Translation

    private static func map(_ options: LibraryIndexOptions) -> LibraryIndexer.Options {
        var mapped = LibraryIndexer.Options()
        mapped.userLibraryRoot = options.userLibraryRoot
        mapped.excludesPackLibraries = options.excludesPackLibraries
        mapped.parsesBackups = options.parsesBackups
        mapped.maxConcurrentParses = options.maxConcurrentParses
        return mapped
    }

    private static func map(_ progress: LibraryIndexer.Progress) -> LibraryIndexProgress {
        var mapped = LibraryIndexProgress()
        mapped.phase = switch progress.phase {
        case .scanning: .scanning
        case .parsing: .parsing
        case .saving: .saving
        case .finished: .finished
        }
        mapped.projectsFound = progress.projectsFound
        mapped.setsParsed = progress.setsParsed
        mapped.setsTotal = progress.setsTotal
        mapped.currentName = progress.currentName
        mapped.fractionComplete = progress.fractionComplete
        return mapped
    }

    private static func map(_ summary: LibraryIndexer.Summary) -> LibraryIndexSummary {
        var mapped = LibraryIndexSummary()
        mapped.projectsIndexed = summary.projectsIndexed
        mapped.setsParsed = summary.setsParsed
        mapped.setsFromCache = summary.setsFromCache
        mapped.projectsWithMissingSamples = summary.projectsWithMissingSamples
        mapped.missingSampleCount = summary.missingSampleCount
        mapped.duration = summary.duration
        mapped.failures = summary.failures.map {
            LibraryIndexFailure(path: $0.path, message: $0.reason)
        }
        return mapped
    }
}
