import ShelfCore
import SwiftUI

/// The project page (DESIGN.md §3.2): the deep view of one project, reached from the library
/// table and dismissed with the breadcrumb.
///
/// `AppModel` holds the summary; everything else — versions, tracks, samples, plugins — is
/// read in `ProjectDetailLoader` off the main actor whenever the open project changes.
struct ProjectScreen: View {
    @Environment(AppModel.self) private var model
    /// The window's player and analysis cache, the same two the bottom bar uses, so the Bounces
    /// panel and the bar are always showing the same playback.
    @Environment(BouncePlayer.self) private var player
    @Environment(BounceAnalysisStore.self) private var analysisStore

    @State private var detail = ProjectDetail()
    @State private var loadFailure: String?
    @State private var bounceSelection = BounceSelection()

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

                // DESIGN.md §3.2 puts the Bounces panel here, under the stats. The SoundCloud
                // strip is still Phase 3 and is omitted; note pins are wired in (#46).
                BouncePlayerPanel(
                    items: detail.bounces,
                    selection: bounceBinding(projectID: projectID),
                    player: player,
                    store: analysisStore,
                    notePins: model.database.notePins)

                bottomRow(summary: summary, projectID: projectID)
            }
            .padding(ShelfMetrics.Padding.screen)
            .frame(maxWidth: ShelfMetrics.Width.contentColumn)
            .frame(maxWidth: .infinity)
        }
        .task(id: projectID) { await load(projectID: projectID) }
    }

    /// Reads and writes the selection through `BounceSelection`, so opening another project
    /// starts with nothing selected rather than inheriting the last one's bounce.
    private func bounceBinding(projectID: Int64) -> Binding<URL?> {
        Binding(
            get: { bounceSelection.selection(for: projectID) },
            set: { bounceSelection.select($0, for: projectID) })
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
