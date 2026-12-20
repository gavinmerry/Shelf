import ShelfCore
import SwiftUI

/// The project page (DESIGN.md §3.2): the deep view of one project, reached from the library
/// table and dismissed with the breadcrumb.
///
/// `AppModel` holds the summary; everything else — versions, tracks, samples, plugins — is
/// read in `ProjectDetailLoader` off the main actor whenever the open project changes.
struct ProjectScreen: View {
    @Environment(AppModel.self) private var model

    @State private var detail = ProjectDetail()
    @State private var loadFailure: String?

    var body: some View {
        Group {
            if let summary = model.openedProject, let projectID = summary.id {
                page(summary: summary, projectID: projectID)
            } else {
                closedState
            }
        }
        .background(ShelfColor.background)
    }

    private var closedState: some View {
        EmptyStateView(
            symbol: "questionmark.folder",
            title: "That project is no longer in your library",
            message: "It may have been removed or renamed since the last scan.",
            actionTitle: "Back to all projects",
            action: { model.closeProject() })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func page(summary: LibraryStore.ProjectSummary, projectID: Int64) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
                ProjectHeaderView(summary: summary)
                ProjectStatsGrid(summary: summary, detail: detail)
                failureBanner

                // The bounces panel — tabs, transport, waveform, note pins and the meter
                // readouts — is the player work in Shelf/Screens/Player/ and is deliberately
                // not built here. It belongs at this point in the stack and needs only
                // `projectID`. The SoundCloud strip below it is Phase 3 and is omitted.

                bottomRow(summary: summary, projectID: projectID)
            }
            .padding(ShelfMetrics.Padding.screen)
            .frame(maxWidth: ShelfMetrics.Width.contentColumn)
            .frame(maxWidth: .infinity)
        }
        .task(id: projectID) { await load(projectID: projectID) }
    }

    @ViewBuilder
    private var failureBanner: some View {
        if let loadFailure {
            ShelfBanner(
                .danger,
                title: "Shelf could not read this project",
                message: loadFailure)
        }
    }

    private func bottomRow(summary: LibraryStore.ProjectSummary, projectID: Int64) -> some View {
        HStack(alignment: .top, spacing: ShelfMetrics.Spacing.group) {
            ProjectTracksPanel(summary: summary, detail: detail)
                .frame(maxWidth: .infinity, alignment: .topLeading)

            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
                ProjectTodoPanel(projectID: projectID, notes: summary.project.notes)
                ProjectVersionsPanel(detail: detail)
                ProjectSamplesPanel(detail: detail)
            }
            .frame(width: 380)
        }
    }

    private func load(projectID: Int64) async {
        detail = ProjectDetail()
        loadFailure = nil
        let loader = ProjectDetailLoader(database: model.database)
        do {
            detail = try await loader.load(projectID: projectID)
        } catch {
            loadFailure = error.localizedDescription
            var empty = ProjectDetail()
            empty.isLoaded = true
            detail = empty
        }
    }
}
