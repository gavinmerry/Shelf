import ShelfCore
import SwiftUI

/// Breadcrumb, status, rating, tags, name, path, Live version, last saved, and the four
/// actions (DESIGN.md §3.2).
///
/// Status, rating and tags write straight through to `AppModel`: they are user data that no
/// rescan can recreate.
struct ProjectHeaderView: View {
    @Environment(AppModel.self) private var model
    /// The window's backup runner, so **Back up now** disables itself while one is already going.
    @Environment(BackupRunner.self) private var backups

    let summary: LibraryStore.ProjectSummary

    @State private var newTag = ""
    @State private var isAddingTag = false

    private var projectID: Int64 { summary.project.id ?? 0 }
    private var row: LibraryRow? { LibraryRow(summary) }
    private var status: ShelfStatus {
        ShelfStatus(storedValue: summary.project.status.rawValue) ?? .idea
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.l) {
            breadcrumb
            badges
            titleRow
        }
    }

    // MARK: - Breadcrumb

    private var breadcrumb: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            Button("\(ShelfGlyph.arrowLeft) All projects") { model.closeProject() }
                .buttonStyle(.shelfLink)
                .keyboardShortcut("[", modifiers: .command)
            Text("/")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
            Text(status.title)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Breadcrumb")
    }

    // MARK: - Status, rating, tags

    private var badges: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            statusMenu
            StarRating(rating: Binding(
                get: { summary.project.rating ?? 0 },
                set: { value in
                    model.enqueueWrite(projectID: projectID) {
                        await model.setRating(value == 0 ? nil : value, projectID: projectID)
                    }
                }))
            tagStrip
            Spacer(minLength: 0)
        }
    }

    private var statusMenu: some View {
        Menu {
            ForEach(ProjectStatus.allCases, id: \.self) { option in
                Button(option.displayName) {
                    model.enqueueWrite(projectID: projectID) { await model.setStatus(option, projectID: projectID) }
                }
            }
        } label: {
            StatusPill(status)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Change this project\(ShelfGlyph.apostrophe)s status")
    }

    @ViewBuilder
    private var tagStrip: some View {
        ForEach(summary.tags, id: \.self) { tag in
            TagChip(tag, onRemove: {
                model.enqueueWrite(projectID: projectID) { await model.removeTag(tag, projectID: projectID) }
            })
        }
        if isAddingTag {
            TextField("New tag", text: $newTag)
                .textFieldStyle(.roundedBorder)
                .frame(width: 120)
                .onSubmit(commitTag)
        } else {
            AddTagChip { isAddingTag = true }
        }
    }

    private func commitTag() {
        let value = newTag
        newTag = ""
        isAddingTag = false
        model.enqueueWrite(projectID: projectID) { await model.addTag(value, projectID: projectID) }
    }

    // MARK: - Title and actions

    private var titleRow: some View {
        HStack(alignment: .bottom, spacing: ShelfMetrics.Spacing.xxl) {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
                Text(summary.project.displayName)
                    .shelfFont(.pageTitle)
                    .foregroundStyle(ShelfColor.text)
                    .lineLimit(2)
                    .textSelection(.enabled)
                subtitle
            }
            Spacer(minLength: ShelfMetrics.Spacing.l)
            actions
        }
    }

    private var subtitle: some View {
        HStack(spacing: 0) {
            ShelfPathLabel(abbreviatedPath)
            if !trailingSubtitle.isEmpty {
                Text("\(ShelfGlyph.separator)\(trailingSubtitle)")
                    .shelfNumeric(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    private var abbreviatedPath: String {
        (summary.project.folderPath as NSString).abbreviatingWithTildeInPath
    }

    /// `Ableton Live 12.4.17 · last saved today 08:41`. Only `Creator` distinguishes point
    /// releases, so this is the only version string worth printing (DESIGN.md §4.2).
    private var trailingSubtitle: String {
        var parts: [String] = []
        if let version = summary.currentSet?.liveVersion, !version.isEmpty {
            parts.append(version)
        }
        if let saved = lastSaved {
            parts.append("last saved \(ProjectDateText.sentenceStamp(saved))")
        }
        return ShelfFormat.joined(parts)
    }

    private var lastSaved: Date? {
        if let mtime = summary.currentSet?.mtime, mtime > 0 {
            return Date(timeIntervalSince1970: mtime)
        }
        return summary.project.lastModified
    }

    private var actions: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            Button(openInLiveTitle) {
                if let row { LibraryActions.openInLive(row) }
            }
            .buttonStyle(.shelfAction)
            .disabled(row?.currentSetURL == nil)
            .help("Open the current set in Ableton Live")

            Button("Show in Finder") {
                if let row { LibraryActions.showInFinder(row) }
            }
            .buttonStyle(.shelfActionSecondary)

            Button("Back up now") {
                backups.backUp(
                    projectFolder: URL(fileURLWithPath: summary.project.folderPath),
                    displayName: summary.project.displayName)
            }
            .buttonStyle(.shelfActionSecondary)
            .disabled(backups.isRunning || summary.project.archived)
            .help(summary.project.archived
                ? "An archived project's folder may have been moved to the Bin, so there is nothing to back up."
                : "Copy this project to every destination set to take backups")

            Button("Archive\(ShelfGlyph.ellipsis)") {
                if let id = summary.project.id { model.archiveProject(id: id) }
            }
            .buttonStyle(.shelfActionSecondary)
            .disabled(summary.project.id == nil)
            // Says what the button does, because it does not archive: the wizard is where the
            // options and the confirmation live (DESIGN.md §6).
            .help("Show this project in the Archive wizard")
        }
        .fixedSize()
    }

    /// `v4` counts every set Shelf has indexed for this project, matching the library row's
    /// `v4 · 27 tracks` meta line.
    private var openInLiveTitle: String {
        "Open v\(max(summary.setCount, 1)) in Live"
    }
}
