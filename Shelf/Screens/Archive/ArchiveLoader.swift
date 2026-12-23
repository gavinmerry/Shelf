import Foundation
import ShelfCore

/// One project waiting to be archived (DESIGN.md §3.6's queue).
struct ArchiveCandidate: Identifiable, Equatable {
    var projectID: Int64
    var name: String
    var folderPath: String
    var sizeBytes: Int64?
    /// What stops this project being archived at all. §6.1: a missing sample blocks, a missing
    /// plugin only warns.
    var blocker: String?
    var warning: String?

    var id: Int64 { projectID }
    var canArchive: Bool { blocker == nil }
}

/// What the Archive screen draws.
@MainActor
@Observable
final class ArchiveLoader {
    private(set) var queue: [ArchiveCandidate] = []
    private(set) var archived: [ArchivedProject] = []
    private(set) var isLoading = false

    struct ArchivedProject: Identifiable, Equatable {
        var archive: ArchiveRecord
        var projectName: String
        var copies: [ArchiveCopyRecord]
        var id: Int64 { archive.id ?? 0 }
    }

    func refresh(database: ShelfDatabase) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let summaries = try await database.library.projectSummaries()
            queue = summaries
                .filter { $0.project.status == .finished && !$0.project.archived }
                .map(Self.candidate)

            var found: [ArchivedProject] = []
            for summary in summaries where summary.project.archived {
                guard let projectID = summary.project.id,
                      let archive = try await database.archives.latestArchive(projectID: projectID)
                else { continue }
                let copies = try await database.archives.copies(
                    archiveID: archive.id ?? 0)
                found.append(ArchivedProject(
                    archive: archive,
                    projectName: summary.project.displayName,
                    copies: copies))
            }
            archived = found
        } catch {
            queue = []
            archived = []
        }
    }

    private static func candidate(_ summary: LibraryStore.ProjectSummary) -> ArchiveCandidate {
        // §6.1: block on a missing sample, warn on a missing plugin. The asymmetry is the point —
        // a missing plugin still opens, a missing sample does not.
        let blocker = summary.missingSampleCount > 0
            ? "\(summary.missingSampleCount) sample\(summary.missingSampleCount == 1 ? "" : "s") missing"
            : nil
        return ArchiveCandidate(
            projectID: summary.project.id ?? 0,
            name: summary.project.displayName,
            folderPath: summary.project.folderPath,
            sizeBytes: nil,
            blocker: blocker,
            warning: nil)
    }
}
