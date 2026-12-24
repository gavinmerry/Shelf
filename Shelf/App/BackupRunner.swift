import Foundation
import Observation
import ShelfCore

/// Runs `SnapshotEngine` for the app, and is the only thing that does (GitHub #48).
///
/// Phase 2 built the engine and its screens, but nothing ever called it: the toolbar's **Back up**
/// and the project page's **Back up now** were still carrying their Phase 1 "arrives in Phase 2"
/// comments, because the screens were reached through the tab bar instead.
///
/// **Every run here is `BackupTrigger.manual`**, which is deliberately *not* filtered by the
/// changed-since-backup proxy: the user pressed the button, so the project is visited whatever the
/// proxy thinks. `SnapshotEngine` compares content digests, so a project that really is unchanged
/// costs a directory walk and writes nothing. That is also why this needs no
/// `latestContentChangeAt` — the only thing `BackupSchedule` filters out for a manual run is
/// archived projects, whose original folder §6.5 may have moved to the Bin.
///
/// **A project goes to every destination marked for backups**, in turn rather than at once. They
/// are typically one disk and one network share, and parallel writes of the same project to a NAS
/// buy nothing while making a partial failure harder to describe. One destination failing does not
/// stop the others — the point of having two is that one being unreachable is survivable — so
/// failures are collected and reported together.
@MainActor
@Observable
final class BackupRunner {
    struct Failure: Identifiable, Equatable {
        let id = UUID()
        var destinationName: String
        var message: String
    }

    struct Summary: Equatable {
        var projectsVisited: Int
        /// Snapshots actually written.
        var written: Int
        /// Projects already identical at a destination, so nothing was written.
        var unchanged: Int
        var failures: [Failure]

        var isClean: Bool { failures.isEmpty }
    }

    private(set) var isRunning = false
    private(set) var currentProjectName: String?
    private(set) var progress: SnapshotProgress?
    private(set) var lastSummary: Summary?
    /// Set when a run could not start at all — no destination yet, or the database refused.
    private(set) var startFailure: String?

    /// Set once, by the window, because `@State` cannot reach `AppModel.database` at init. Until
    /// then every action is a no-op rather than a crash — the window configures it on appear, so
    /// the gap is a frame.
    private var database: ShelfDatabase?
    private var task: Task<Void, Never>?

    init() {}

    func configure(database: ShelfDatabase) {
        guard self.database == nil else { return }
        self.database = database
    }

    /// False until the window has handed over the database, which is what the buttons disable on.
    var isReady: Bool { database != nil }

    var fractionComplete: Double? {
        guard let progress, progress.filesTotal > 0 else { return nil }
        return Double(progress.filesHashed) / Double(progress.filesTotal)
    }

    /// `Backing up Night Bus Home · 128 of 512 files`.
    var statusText: String? {
        guard isRunning else { return nil }
        guard let name = currentProjectName else { return "Backing up\(ShelfGlyph.ellipsis)" }
        guard let progress, progress.filesTotal > 0 else { return "Backing up \(name)" }
        return "Backing up \(name) · \(progress.filesHashed) of \(progress.filesTotal) files"
    }

    func cancel() {
        task?.cancel()
    }

    func dismissSummary() {
        lastSummary = nil
        startFailure = nil
    }

    /// One project — the project page's **Back up now**.
    func backUp(projectFolder: URL, displayName: String) {
        start { [(folder: projectFolder, name: displayName)] }
    }

    /// Every project a manual run covers — the toolbar's **Back up**.
    func backUpEveryProject() {
        start { [weak self] in
            guard let self, let database else { return [] }
            // The real facts now, not a minimal stand-in (GitHub #59). A manual run is
            // deliberately unfiltered, so dates were not needed for *this* trigger — but assembling
            // them here is what lets the automatic ones, which do filter, ask the same question of
            // the same answer. It also picks up `status == .archived`, which the stand-in missed:
            // it checked only the `archived` flag, so a project the user had filed as Archived was
            // still visited.
            let facts = try await ProjectBackupFactsReader(database: database).facts()
            // Asked rather than filtered here, so "which projects does a run cover" has one
            // answer shared with the automatic triggers.
            return BackupSchedule.projects(needingBackupFrom: facts, for: .manual)
                .map { (folder: URL(fileURLWithPath: $0.folderPath), name: $0.displayName) }
        }
    }

    private func start(
        _ projects: @escaping @MainActor () async throws -> [(folder: URL, name: String)]
    ) {
        guard !isRunning else { return }
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            isRunning = true
            startFailure = nil
            lastSummary = nil
            defer {
                isRunning = false
                currentProjectName = nil
                progress = nil
            }
            do {
                await run(try await projects())
            } catch {
                startFailure = error.localizedDescription
            }
        }
    }

    private func run(_ projects: [(folder: URL, name: String)]) async {
        guard let database else {
            startFailure = "Shelf is still opening its library."
            return
        }
        let destinations: [DestinationRecord]
        do {
            destinations = try await database.destinations.destinationsForBackups()
        } catch {
            startFailure = error.localizedDescription
            return
        }
        guard !destinations.isEmpty else {
            // Not a failed run so much as nothing to run to, and Backups & health is where that
            // is fixed — so it is said rather than reported as an error.
            startFailure = "No destination is set to take backups yet. Add one in Backups & health."
            return
        }
        guard !projects.isEmpty else {
            lastSummary = Summary(projectsVisited: 0, written: 0, unchanged: 0, failures: [])
            return
        }

        let engine = SnapshotEngine(database: database)
        let snapshots = database.snapshots
        var written = 0
        var unchanged = 0
        var failures: [Failure] = []
        var visited = 0

        for project in projects {
            if Task.isCancelled { break }
            currentProjectName = project.name
            progress = nil
            visited += 1

            for destination in destinations {
                if Task.isCancelled { break }
                do {
                    let outcome = try await engine.snapshot(
                        projectFolder: project.folder,
                        displayName: project.name,
                        to: destination,
                        progress: { [weak self] update in
                            // The engine reports from whatever executor it is on, so this hops
                            // rather than assuming.
                            Task { @MainActor in self?.progress = update }
                        })

                    switch outcome.result {
                    case let .unchanged(matching):
                        unchanged += 1
                        // Required, not housekeeping. An unchanged run writes no row, so stamping
                        // `verified_at` on the one it matched is the only way to record "still
                        // identical, checked just now". Without it a project saved *during* a run
                        // latches: its mtime lands after that run's `created_at`, every later run
                        // matches the digest and writes nothing, and the Library's BACKUP column
                        // reads "Changed since backup" for ever. See `ProjectBackupFacts
                        // .lastConfirmed`.
                        try await snapshots.markVerified(id: matching)
                    case .written:
                        written += 1
                    }
                } catch is CancellationError {
                    break
                } catch {
                    failures.append(Failure(
                        destinationName: destination.name,
                        message: "\(project.name): \(error.localizedDescription)"))
                }
            }
        }

        lastSummary = Summary(
            projectsVisited: visited, written: written, unchanged: unchanged, failures: failures)
    }
}
