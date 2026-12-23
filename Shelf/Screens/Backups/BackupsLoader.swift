import Foundation
import ShelfCore
import ShelfPlatform

/// Everything the Backups & health screen draws, loaded off the main actor.
///
/// Each destination is probed in its own task: a dead network mount can block `stat` for the
/// better part of a minute, and one unreachable NAS must not stop the other cards appearing.
@MainActor
@Observable
final class BackupsLoader {
    private(set) var destinations: [DestinationRecord] = []
    private(set) var statuses: [Int64: DestinationStatus] = [:]
    private(set) var health = ProjectHealthReport()
    private(set) var snapshots: [SnapshotRecord] = []
    /// The one global schedule, so each destination card can show the rule that really applies to
    /// it (DESIGN.md §11, GitHub #18). Starts at the shipped default, which is also what an
    /// unreadable settings row falls back to.
    private(set) var schedule = BackupSchedulePolicy.standard
    private(set) var isLoading = false
    private(set) var loadFailure: String?

    /// Nil until a snapshot has actually been taken for the selected project, so the timeline can
    /// say so rather than show an invented row.
    private(set) var selectedProjectName: String?

    private var probeTasks: [Int64: Task<Void, Never>] = [:]

    func refresh(database: ShelfDatabase, selectedProjectID: Int64?) async {
        isLoading = true
        defer { isLoading = false }
        do {
            destinations = try await database.destinations.destinations()
            schedule = try await database.settings.backupSchedulePolicy()
            health = try await ProjectHealthReader(database: database).report()
            if let selectedProjectID {
                snapshots = try await loadSnapshots(database: database, projectID: selectedProjectID)
            } else {
                snapshots = []
            }
            loadFailure = nil
        } catch {
            loadFailure = String(describing: error)
        }
        probeAll()
    }

    private func loadSnapshots(
        database: ShelfDatabase,
        projectID: Int64
    ) async throws -> [SnapshotRecord] {
        guard let project = try await database.library.project(id: projectID) else { return [] }
        selectedProjectName = project.displayName
        guard let identity = try await database.snapshots.identity(folderPath: project.folderPath)
        else { return [] }
        return try await database.snapshots.snapshots(backupID: identity.backupID)
    }

    /// One task per destination, so the slowest cannot hold up the rest.
    private func probeAll() {
        for task in probeTasks.values { task.cancel() }
        probeTasks = [:]
        for destination in destinations {
            guard let id = destination.id else { continue }
            probeTasks[id] = Task { [weak self] in
                let prober = DestinationProber()
                let probe = await prober.probe(path: destination.path)
                guard !Task.isCancelled else { return }
                let connection = DestinationStatusRules.classify(record: destination, probe: probe)
                self?.statuses[id] = DestinationStatus(
                    destinationID: id, connection: connection, probe: probe)
            }
        }
    }

    func status(for destination: DestinationRecord) -> DestinationStatus? {
        guard let id = destination.id else { return nil }
        return statuses[id]
    }

    /// Called when the screen goes away. Not a `deinit`: `probeTasks` is main-actor isolated and
    /// `deinit` is not, and a probe left running would hold a reference to a screen nobody is
    /// looking at while it waits out a dead mount's timeout.
    func cancelProbes() {
        for task in probeTasks.values { task.cancel() }
        probeTasks = [:]
    }
}
