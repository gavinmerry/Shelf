import ShelfCore
import SwiftUI

/// The detail panel for the selected row (DESIGN.md §3.1).
///
/// Everything here comes from `LibraryStore.ProjectSummary`, which the model already holds. The
/// full bounce, set-version and plugin lists need per-project queries and live on the project page.
struct LibraryDetailPanel: View {
    @Environment(AppModel.self) private var model

    let row: LibraryRow

    @State private var notes: String = ""
    @State private var loadedNotesFor: Int64?
    @State private var newTag: String = ""
    @State private var isAddingTag = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
                header
                actions
                stats
                Group {
                    samples
                    plugins
                    notesSection
                    tagsSection
                }
            }
            .padding(ShelfMetrics.Padding.screen)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: ShelfMetrics.Width.detailPanel)
        .background(ShelfColor.surface)
        .overlay(alignment: .leading) {
            Rectangle().fill(ShelfColor.border).frame(width: ShelfMetrics.Spacing.hairline)
        }
        .accessibilityLabel("Selected project")
        .task(id: row.id) { loadNotes() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                StatusPill(row.shelfStatus)
                Spacer(minLength: 0)
                StarRating(rating: Binding(
                    get: { row.rating ?? 0 },
                    set: { value in
                        model.enqueueWrite(projectID: row.id) {
                            await model.setRating(value == 0 ? nil : value, projectID: row.id)
                        }
                    }
                ))
            }

            Text(row.name)
                .shelfFont(.panelTitle)
                .foregroundStyle(ShelfColor.text)
                .lineLimit(2)

            ShelfPathLabel(row.folderPath)

            Button("Open project page \(ShelfGlyph.arrowRight)") { model.openProject(id: row.id) }
                .buttonStyle(.shelfLink)
        }
    }

    private var actions: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            Button("Open in Live") { LibraryActions.openInLive(row) }
                .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.smallButton))
                .disabled(row.currentSetURL == nil)
            Button("Show in Finder") { LibraryActions.showInFinder(row) }
                .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.smallButton))
        }
    }

    private var stats: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: ShelfMetrics.Spacing.m),
                      GridItem(.flexible(), spacing: ShelfMetrics.Spacing.m)],
            spacing: ShelfMetrics.Spacing.m
        ) {
            ShelfStatTile(label: "BPM", value: row.bpmText)
            ShelfStatTile(label: "Key", value: row.keyText)
            ShelfStatTile(
                label: "Length",
                value: row.lengthText,
                valueSize: row.isSessionIdea ? .small : .tile,
                isNumeric: !row.isSessionIdea)
            ShelfStatTile(label: "Tracks", value: row.trackCount.map(ShelfFormat.count) ?? ShelfGlyph.emDash)
        }
    }

    private var samples: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
            ShelfSectionLabel("Samples")
            HealthBadge(row.samplesHealth, style: .plain)
            if row.missingSampleCount > 0 {
                Text("Live will open the set with those clips silent.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var plugins: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
            ShelfSectionLabel("Plugins (\(row.pluginCount))")
            if model.isMissingPlugins(row.summary) {
                HealthBadge(.missingPlugins(1), style: .plain)
            }
            Text("The full plugin list is on the project page.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
            ShelfSectionLabel("Notes")
            ShelfTextArea(text: $notes, prompt: "What needs doing in this project?")
                .onChange(of: notes) { _, value in
                    guard loadedNotesFor == row.id else { return }
                    model.scheduleNotesSave(value, projectID: row.id)
                }
        }
    }

    private var tagsSection: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
            ShelfSectionLabel("Tags")
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 72), spacing: ShelfMetrics.Spacing.s, alignment: .leading)],
                alignment: .leading,
                spacing: ShelfMetrics.Spacing.s
            ) {
                ForEach(row.tags, id: \.self) { tag in
                    TagChip(tag, onRemove: {
                        model.enqueueWrite(projectID: row.id) { await model.removeTag(tag, projectID: row.id) }
                    })
                }
            }
            if isAddingTag {
                TextField("New tag", text: $newTag)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let value = newTag
                        newTag = ""
                        isAddingTag = false
                        model.enqueueWrite(projectID: row.id) { await model.addTag(value, projectID: row.id) }
                    }
            } else {
                AddTagChip { isAddingTag = true }
            }
        }
    }

    private func loadNotes() {
        notes = row.summary.project.notes
        loadedNotesFor = row.id
    }
}
