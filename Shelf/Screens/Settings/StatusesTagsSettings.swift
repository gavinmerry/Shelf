import ShelfCore
import SwiftUI

/// Settings → Statuses & tags (DESIGN.md §3.5).
///
/// Statuses are read-only here on purpose: `ProjectStatus` is a fixed enum stored as a string
/// column, so a custom status needs a schema change. Tags are fully editable, because
/// `UserDataStore` already renames and deletes them.
struct StatusesTagsSettings: View {
    @Environment(AppModel.self) private var model

    @State private var tagPendingRename: String?
    @State private var isRenaming = false
    @State private var renameText = ""
    @State private var tagPendingDeletion: String?
    @State private var isDeleting = false
    @State private var failure: String?

    var body: some View {
        Group {
            Section {
                statusRow
            } header: {
                ShelfSectionHeader("Statuses & tags")
            }

            Section {
                tagRows
            } header: {
                ShelfSectionLabel("Tags")
            }

            Section {
                autoArchiveRow
            }
        }
        .alert("Rename tag", isPresented: $isRenaming) {
            TextField("Tag", text: $renameText)
            Button("Rename") { confirmRename() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every project tagged \(label(tagPendingRename ?? "")) gets the new name.")
        }
        .alert(
            "Delete this tag?",
            isPresented: $isDeleting,
            presenting: tagPendingDeletion
        ) { tag in
            Button("Delete", role: .destructive) { delete(tag) }
            Button("Cancel", role: .cancel) {}
        } message: { tag in
            Text("\(label(tag)) is removed from every project. Notes, ratings and to-dos are untouched.")
        }
    }

    // MARK: - Statuses

    private var statusRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.l) {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                ForEach(ShelfStatus.allCases) { status in
                    StatusPill(status, size: .regular)
                }
                AddStatusPill {}
                    .disabled(true)
                    .help("Custom statuses need a change to the library file.")
                Spacer(minLength: 0)
            }
            SettingsNotYetNote(
                text: "These five are fixed. A project\(ShelfGlyph.apostrophe)s status is stored as "
                    + "one of them, so adding your own needs a change to the library file "
                    + "\(ShelfGlyph.emDash) there is no editor behind this yet.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Tags

    @ViewBuilder
    private var tagRows: some View {
        if model.tags.isEmpty {
            SettingsCaption("No tags yet. Add them to a project from the library.")
        } else {
            ForEach(model.tags) { tag in
                LabeledContent {
                    HStack(spacing: ShelfMetrics.Spacing.s) {
                        Button("Rename\(ShelfGlyph.ellipsis)") { startRename(tag.tag) }
                            .buttonStyle(.shelfQuiet)
                        Button("Delete") {
                            tagPendingDeletion = tag.tag
                            isDeleting = true
                        }
                        .buttonStyle(.shelfQuiet)
                    }
                } label: {
                    HStack(spacing: ShelfMetrics.Spacing.m) {
                        TagChip(tag.tag)
                        Text(ShelfFormat.count(tag.projectCount))
                            .shelfNumeric(.small)
                            .foregroundStyle(ShelfColor.muted)
                        Text(tag.projectCount == 1 ? "project" : "projects")
                            .shelfFont(.small)
                            .foregroundStyle(ShelfColor.muted)
                    }
                }
            }
        }

        if let failure {
            SettingsCaption(failure)
        }
    }

    // MARK: - Auto-archive

    private var autoArchiveRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Toggle("Move projects untouched for 6 months to Archived", isOn: .constant(false))
                .disabled(true)
                .help("Nothing changes a project\(ShelfGlyph.apostrophe)s status on its own yet.")
            SettingsNotYetNote(
                text: "Nothing in Shelf changes a status on its own yet, so this stays off rather "
                    + "than storing a preference no one reads.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions

    private func label(_ tag: String) -> String {
        tag.hasPrefix("#") ? tag : "#\(tag)"
    }

    private func startRename(_ tag: String) {
        renameText = tag
        tagPendingRename = tag
        isRenaming = true
    }

    private func confirmRename() {
        guard let tag = tagPendingRename else { return }
        let newName = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !newName.isEmpty, newName != tag else { return }
        perform { try await model.database.userData.renameTag(tag, to: newName) }
    }

    private func delete(_ tag: String) {
        perform { try await model.database.userData.deleteTag(tag) }
    }

    private func perform(_ work: @MainActor @escaping () async throws -> Void) {
        Task { @MainActor in
            do {
                try await work()
                failure = nil
                await model.reload()
            } catch {
                failure = "Shelf could not change that tag: \(error.localizedDescription)"
            }
        }
    }
}
