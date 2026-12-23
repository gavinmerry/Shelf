import ShelfCore
import SwiftUI

/// The Archive screen (DESIGN.md §3.6).
///
/// Three columns: the ready-to-archive queue, the wizard for the project at the front of it, and
/// the list of what has already been archived. Like the Backups screen, they collapse into one
/// stack on a narrow window rather than clipping (issue #2).
struct ArchiveScreen: View {
    @Environment(AppModel.self) private var model
    @State private var loader = ArchiveLoader()

    private static let threeColumnWidth: CGFloat = 1_100

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
                    header
                    columns(isWide: proxy.size.width >= Self.threeColumnWidth)
                }
                .padding(ShelfMetrics.Padding.screen)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ShelfColor.background)
        }
        .task(id: model.projects.count) {
            await loader.refresh(database: model.database)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Text("Archive")
                .shelfFont(.pageTitle)
                .foregroundStyle(ShelfColor.text)
            Text("Turn a finished project into one self-contained zip: every sample collected, "
                + "checked, copied to every destination you choose, and verified. Unzip it on any "
                + "Mac and it opens with nothing missing.")
                .shelfFont(.body)
                .foregroundStyle(ShelfColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func columns(isWide: Bool) -> some View {
        if isWide {
            HStack(alignment: .top, spacing: ShelfMetrics.Spacing.group) {
                queue.frame(maxWidth: 300, alignment: .top)
                wizard.frame(maxWidth: .infinity, alignment: .top)
                archivedList.frame(maxWidth: 320, alignment: .top)
            }
        } else {
            VStack(spacing: ShelfMetrics.Spacing.group) {
                queue
                wizard
                archivedList
            }
        }
    }

    private var current: ArchiveCandidate? {
        if let selected = model.archiveSelection {
            if let match = loader.queue.first(where: { $0.projectID == selected }) { return match }
        }
        return loader.queue.first
    }

    private var queue: some View {
        ArchiveQueuePanel(
            candidates: loader.queue,
            selectedID: current?.projectID,
            onSelect: { model.archiveSelection = $0 })
    }

    @ViewBuilder
    private var wizard: some View {
        if let current {
            ArchiveWizardPanel(candidate: current)
        } else {
            ShelfPanel("Nothing to archive") {
                Text("Projects appear here once you mark them Finished. Nothing is archived "
                    + "automatically.")
                    .shelfFont(.body)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var archivedList: some View {
        ArchivedListPanel(projects: loader.archived)
    }
}

/// The **Ready to archive** queue: Finished projects that have not been archived yet.
struct ArchiveQueuePanel: View {
    let candidates: [ArchiveCandidate]
    let selectedID: Int64?
    let onSelect: (Int64) -> Void

    var body: some View {
        ShelfPanel("Ready to archive", subtitle: subtitle) {
            if candidates.isEmpty {
                Text("No finished projects are waiting.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
            } else {
                ForEach(candidates) { candidate in
                    Button { onSelect(candidate.projectID) } label: {
                        row(candidate)
                    }
                    .buttonStyle(.plain)
                }
                Text("Projects are archived one at a time, in this order. You can keep working in "
                    + "Live meanwhile.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var subtitle: String? {
        candidates.isEmpty ? nil : "\(candidates.count) finished"
    }

    private func row(_ candidate: ArchiveCandidate) -> some View {
        ShelfCard(.inset, spacing: ShelfMetrics.Spacing.xs) {
            Text(candidate.name)
                .shelfFont(.bodyEmphasis)
                .foregroundStyle(ShelfColor.text)
                .lineLimit(1)
            if let blocker = candidate.blocker {
                Text(blocker)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.danger.foreground)
            } else {
                Text("Ready")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: ShelfMetrics.Radius.control)
                .strokeBorder(
                    candidate.projectID == selectedID ? ShelfColor.accent : .clear,
                    lineWidth: 1)
        }
        .accessibilityLabel("\(candidate.name). \(candidate.blocker ?? "Ready to archive")")
    }
}

/// The **Archived** list (DESIGN.md §3.6, right-hand column).
struct ArchivedListPanel: View {
    let projects: [ArchiveLoader.ArchivedProject]

    var body: some View {
        ShelfPanel("Archived", subtitle: subtitle) {
            if projects.isEmpty {
                Text("Nothing has been archived yet.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
            } else {
                ForEach(projects) { project in
                    ShelfCard(.inset, spacing: ShelfMetrics.Spacing.xs) {
                        Text(project.projectName)
                            .shelfFont(.bodyEmphasis)
                            .foregroundStyle(ShelfColor.text)
                        ForEach(project.copies) { copy in
                            Text(copy.state.displayName)
                                .shelfFont(.small)
                                .foregroundStyle(copy.state.isVerified
                                    ? ShelfColor.ok.foreground
                                    : ShelfColor.muted)
                        }
                        Text(ShelfFormat.fileSize(project.archive.size))
                            .shelfFont(.mono(.micro))
                            .foregroundStyle(ShelfColor.muted)
                    }
                }
                Text("Unarchiving copies the zip back, unpacks it into your Projects folder and "
                    + "checks it opens cleanly.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var subtitle: String? {
        projects.isEmpty ? nil : "\(projects.count) project\(projects.count == 1 ? "" : "s")"
    }
}
