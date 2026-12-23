import Foundation
import Observation
import ShelfCore
import ShelfPlatform

/// One destination card's worth of state (DESIGN.md §3.3).
struct DestinationCard: Identifiable, Equatable, Sendable {
    var record: DestinationRecord
    /// Nil until the first probe of this folder comes back. "Not known yet" is not
    /// "not connected", and the card says so rather than guessing.
    var status: DestinationStatus?
    /// The newest snapshot written to this destination, for any project. Nil means no backup
    /// has ever run here — never a made-up date.
    var lastRunAt: Date?

    var id: Int64 { record.id ?? -1 }
}

/// One row of the snapshot timeline.
struct SnapshotTimelineRow: Identifiable, Equatable, Sendable {
    var id: Int64
    var createdAt: Date
    var fileCount: Int
    var bytesAdded: Int64
    var bytesTotal: Int64
    /// Where it was written. A project can be snapshotted to more than one destination, and the
    /// timeline merges them, so each row has to say which drive it is on.
    var destinationName: String
    var isVerified: Bool
}

/// The middle column's subject: one project, its snapshots, and whether it has been saved since.
struct SnapshotTimeline: Equatable, Sendable {
    var projectID: Int64
    var projectName: String
    var folderPath: String
    var lastModified: Date?
    /// Newest first, as the timeline draws them.
    var rows: [SnapshotTimelineRow]

    var latestAt: Date? { rows.first?.createdAt }
    var hasEverBackedUp: Bool { !rows.isEmpty }
}

/// Loads everything Backups & health shows (DESIGN.md §3.3), and performs the one change the
/// screen can make today: adding and removing a destination.
///
/// Probing is the reason this is a loader and not a computed property. `DestinationProber` has to
/// reach a folder that may be on an unplugged drive or a share that never answers, so it runs off
/// the first paint: the cards appear immediately with `status == nil` and fill in as each probe
/// comes back.
@MainActor
@Observable
final class BackupsLoader {
    private(set) var destinations: [DestinationCard] = []
    private(set) var health: ProjectHealthReport?
    private(set) var timeline: SnapshotTimeline?
    private(set) var isLoading = false
    private(set) var isProbing = false
    /// Set when a read or a write failed, shown as a banner. Cleared by the next success.
    private(set) var failure: String?
    /// A refused folder, in `DestinationPolicy`'s own words (they already name the conflict).
    var addRejection: String?

    private let prober: DestinationProber
    private var loadID = 0

    init(prober: DestinationProber = DestinationProber()) {
        self.prober = prober
    }

    // MARK: - Loading

    /// Reads the destinations and the snapshot timeline, then probes each folder.
    func refresh(database: ShelfDatabase, project: LibraryStore.ProjectSummary?) async {
        loadID += 1
        let id = loadID
        isLoading = true
        defer { if id == loadID { isLoading = false } }

        do {
            let records = try await database.destinations.destinations()
            var cards: [DestinationCard] = []
            cards.reserveCapacity(records.count)
            for record in records {
                let previous = destinations.first { $0.record.id == record.id }
                var card = DestinationCard(record: record, status: previous?.status)
                if let destinationID = record.id {
                    card.lastRunAt = try await database.snapshots
                        .snapshots(destinationID: destinationID).last?.createdAt
                }
                cards.append(card)
            }
            guard id == loadID else { return }
            destinations = cards
            timeline = try await Self.timeline(database: database, project: project, cards: cards)
            failure = nil
        } catch {
            guard id == loadID else { return }
            failure = error.localizedDescription
        }

        await probeDestinations(id: id)
    }

    /// The health column, rebuilt from the database. Separate from `refresh` because it is driven
    /// by the library rather than by the destinations, and because the plugin scan arrives late.
    func refreshHealth(database: ShelfDatabase, plugins: PluginLibrarySummary?) async {
        do {
            health = try await ProjectHealthReader(database: database).report(plugins: plugins)
        } catch {
            failure = error.localizedDescription
        }
    }

    private static func timeline(
        database: ShelfDatabase,
        project: LibraryStore.ProjectSummary?,
        cards: [DestinationCard]
    ) async throws -> SnapshotTimeline? {
        guard let project, let projectID = project.project.id else { return nil }
        let names = Dictionary(
            cards.compactMap { card in card.record.id.map { ($0, card.record.name) } },
            uniquingKeysWith: { first, _ in first })

        var rows: [SnapshotTimelineRow] = []
        if let identity = try await database.snapshots.identity(folderPath: project.project.folderPath) {
            let records = try await database.snapshots.snapshots(backupID: identity.backupID)
            rows = records.compactMap { record in
                guard let id = record.id else { return nil }
                return SnapshotTimelineRow(
                    id: id,
                    createdAt: record.createdAt,
                    fileCount: record.fileCount,
                    bytesAdded: record.bytesAdded,
                    bytesTotal: record.bytesTotal,
                    // A destination the user removed keeps its snapshots (the row is a soft
                    // delete), so the name may no longer be in `cards`.
                    destinationName: names[record.destinationID] ?? "a removed destination",
                    isVerified: record.verifiedAt != nil)
            }
        }

        return SnapshotTimeline(
            projectID: projectID,
            projectName: project.project.displayName,
            folderPath: project.project.folderPath,
            lastModified: project.project.lastModified,
            rows: rows)
    }

    // MARK: - Probing

    /// Probes every destination, one card at a time so a share that times out does not hold up
    /// the drive that is plugged in.
    private func probeDestinations(id: Int) async {
        guard !destinations.isEmpty else { return }
        isProbing = true
        defer { if id == loadID { isProbing = false } }

        for card in destinations {
            let probe = await prober.probe(path: card.record.path)
            guard id == loadID else { return }
            guard let index = destinations.firstIndex(where: { $0.record.id == card.record.id })
            else { continue }
            destinations[index].status = DestinationStatusRules.status(
                record: destinations[index].record, probe: probe)
        }
    }

    // MARK: - Adding and removing

    /// Adds a folder as a destination, or returns why it cannot be one.
    ///
    /// The rejection is `DestinationPolicy`'s, verbatim: its messages already name the folder
    /// that conflicts, and they are written for the user (DESIGN.md §5).
    @discardableResult
    func add(
        kind: DestinationKind,
        folder: URL,
        database: ShelfDatabase,
        project: LibraryStore.ProjectSummary?
    ) async -> DestinationRejection? {
        let path = folder.standardizedFileURL.path
        do {
            let context = try await database.destinations.policyContext(
                applicationSupportPath: Self.applicationSupportPath(of: database))
            if let rejection = DestinationPolicy.rejection(forCandidatePath: path, in: context) {
                addRejection = rejection.message
                return rejection
            }
            try await database.destinations.add(
                kind: kind,
                name: Self.suggestedName(for: folder),
                path: path)
            addRejection = nil
            failure = nil
            await refresh(database: database, project: project)
            return nil
        } catch {
            failure = error.localizedDescription
            return nil
        }
    }

    /// A soft delete: the row stays so snapshots and archive copies keep resolving, and nothing
    /// on disk is touched (`DestinationStore.remove`).
    func remove(
        id: Int64,
        database: ShelfDatabase,
        project: LibraryStore.ProjectSummary?
    ) async {
        do {
            try await database.destinations.remove(id: id)
            failure = nil
            await refresh(database: database, project: project)
        } catch {
            failure = error.localizedDescription
        }
    }

    func setRoles(
        useForBackups: Bool,
        useForArchives: Bool,
        id: Int64,
        database: ShelfDatabase,
        project: LibraryStore.ProjectSummary?
    ) async {
        do {
            try await database.destinations.setRoles(
                useForBackups: useForBackups, useForArchives: useForArchives, id: id)
            failure = nil
            await refresh(database: database, project: project)
        } catch {
            failure = error.localizedDescription
        }
    }

    func dismissRejection() {
        addRejection = nil
    }

    func dismissFailure() {
        failure = nil
    }

    // MARK: - Helpers

    /// `~/Library/Application Support/Shelf` — the folder holding the database, so a test
    /// database's own folder is protected too rather than the real install's.
    static func applicationSupportPath(of database: ShelfDatabase) -> String {
        database.fileURL.deletingLastPathComponent().standardizedFileURL.path
    }

    /// The folder's own name, which is what the user already calls the drive or the share. They
    /// can tell the cards apart by the path underneath if two folders share a name.
    static func suggestedName(for folder: URL) -> String {
        let name = folder.standardizedFileURL.lastPathComponent
        return name.isEmpty ? folder.standardizedFileURL.path : name
    }
}
