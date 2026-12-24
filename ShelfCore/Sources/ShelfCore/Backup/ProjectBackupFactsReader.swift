import Foundation

/// Assembles `ProjectBackupFacts` for the whole library in one pass (GitHub #59).
///
/// `BackupSchedule` has defined "changed since backup" since Phase 2 and documented both its inputs
/// as "already in the database after a Phase 1 scan" — and nothing assembled them. So three things
/// DESIGN.md specifies had nothing behind them: the Library's BACKUP column (§3.1), the
/// "Back up N changed" count, and the daily and on-Live-quit triggers (§5), both of which ask for
/// changed projects only and so visited either all of them or none.
///
/// Beside `ProjectHealthReader` and shaped like it, so the column and the triggers share one
/// definition of the facts rather than each growing their own.
///
/// **Three reads, not three per project.** One for the summaries, one for the newest content
/// change per project, one for the newest confirmation per backup id. A 200-project library costs
/// the same as a one-project library, which it has to: §3.1 draws this for every row.
public struct ProjectBackupFactsReader: Sendable {
    public let database: ShelfDatabase

    public init(database: ShelfDatabase) {
        self.database = database
    }

    /// Facts for every project the scan knows about, in the order `projectSummaries()` returns.
    public func facts() async throws -> [ProjectBackupFacts] {
        let summaries = try await database.library.projectSummaries()
        return try await self.facts(for: summaries)
    }

    /// For summaries the caller already has — the Library has them to draw its rows, and reading
    /// them a second time to answer a question about those same rows would be waste.
    public func facts(
        for summaries: [LibraryStore.ProjectSummary]
    ) async throws -> [ProjectBackupFacts] {
        async let changes = database.library.latestContentChanges()
        async let confirmations = database.snapshots.latestConfirmations()
        async let identities = database.snapshots.identitiesByFolderPath()
        return try await ProjectBackupFactsReader.assemble(
            summaries: summaries,
            latestContentChanges: changes,
            latestConfirmations: confirmations,
            identitiesByFolderPath: identities)
    }

    /// The join, with no database in it so it can be tested without one.
    ///
    /// A project with no identity row has never been backed up, which is `lastConfirmedAt == nil`
    /// — the "Never" (red) state in §3.1 — and is different from a project whose identity exists
    /// but has no snapshot on any destination. Both read as never confirmed, and both should: an
    /// identity is minted when a run starts, so one with no snapshots means no run has finished.
    public static func assemble(
        summaries: [LibraryStore.ProjectSummary],
        latestContentChanges: [Int64: Date],
        latestConfirmations: [String: Date],
        identitiesByFolderPath: [String: ProjectBackupIdentity]
    ) -> [ProjectBackupFacts] {
        summaries.compactMap { summary in
            guard let projectID = summary.project.id else { return nil }
            // Normalised, because `adoptIdentity` stores `PathKey.normalise(folderPath)` while
            // `LibraryStore.save` stores the path as given — so a project recorded with a
            // trailing slash would find no identity and read "never backed up" for ever.
            //
            // Unicode form needs no help *here*: Swift compares and hashes strings by canonical
            // equivalence, so a dictionary keyed with the composed spelling is found by the
            // decomposed one either way. It matters in SQLite, where `=` is byte-wise, which is
            // why `adoptIdentity` normalises before it writes.
            let key = PathKey.normalise(summary.project.folderPath)
            let backupID = identitiesByFolderPath[key]?.backupID
            return ProjectBackupFacts(
                projectID: projectID,
                folderPath: summary.project.folderPath,
                displayName: summary.project.displayName,
                latestContentChangeAt: latestContentChanges[projectID],
                lastConfirmedAt: backupID.flatMap { latestConfirmations[$0] },
                // Both halves, because the two mean different things: `archived` is "the folder
                // was moved to the Bin", the status is "the user called it finished and filed".
                // Either way there is nothing left in the project folder to back up (DESIGN.md
                // §6.5), and `BackupSchedule` is what drops them.
                isArchived: summary.project.archived || summary.project.status == .archived)
        }
    }
}
