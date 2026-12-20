import ShelfCore
import SwiftUI

/// "Missing on this Mac" (DESIGN.md §3.4): every plugin a set asks for that Shelf could not
/// find, with the projects and tracks that break when the set opens.
///
/// Only rows the matcher is willing to stand behind reach this panel. A device it could not
/// identify is not listed: a false "Missing" is worse than saying nothing.
struct MissingPluginsPanel: View {
    let rows: [PluginRow]
    let unknownCount: Int
    let onOpenProject: (Int64) -> Void

    var body: some View {
        ShelfCard(.panel) {
            Text("Missing on this Mac")
                .shelfFont(.sectionHeading)
                .foregroundStyle(rows.isEmpty ? ShelfColor.text : ShelfColor.danger.foreground)
                .accessibilityAddTraits(.isHeader)

            if rows.isEmpty {
                Text("Every plugin your sets use is installed on this Mac.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(rows) { row in
                    MissingPluginCard(row: row, onOpenProject: onOpenProject)
                }
            }

            if unknownCount > 0 {
                Text(unknownNote)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Said plainly rather than folded into the missing count, which would be a false positive.
    private var unknownNote: String {
        let devices = unknownCount == 1 ? "1 device" : "\(unknownCount) devices"
        return "\(devices) could not be identified from the set, so Shelf makes no claim either way."
    }
}

private struct MissingPluginCard: View {
    let row: PluginRow
    let onOpenProject: (Int64) -> Void

    /// A plugin can sit on dozens of tracks in a set; the rail is 380pt wide, so both lists
    /// are capped and the remainder counted.
    private static let trackLimit = 3
    private static let projectLimit = 6

    var body: some View {
        ShelfCard(.inset, padding: ShelfMetrics.Padding.card, spacing: ShelfMetrics.Spacing.m) {
            header
            if let summary = row.attentionSummaryLine {
                Text(summary)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = row.note {
                Text(note)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(row.projects.prefix(Self.projectLimit)) { project in
                projectLink(project)
            }
            if row.projects.count > Self.projectLimit {
                Text("+\(row.projects.count - Self.projectLimit) more projects")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: ShelfMetrics.Spacing.m) {
            Text(row.name)
                .shelfFont(.bodyStrong)
                .foregroundStyle(ShelfColor.text)
            Spacer(minLength: 0)
            Text(subtitle)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .lineLimit(1)
        }
    }

    /// "XLN Audio · AU", or just the format when the set recorded no vendor.
    private var subtitle: String {
        let text = row.makerFormatDisplay
        return text.isEmpty ? ShelfGlyph.emDash : text
    }

    /// "Night Bus Home (Pad, Vox chop, Master)", or "… +16 more" past three tracks.
    private func label(for project: PluginProjectReference) -> String {
        let names = project.trackNames
        guard !names.isEmpty else { return project.name }
        let shown = names.prefix(Self.trackLimit).joined(separator: ", ")
        let extra = names.count - min(names.count, Self.trackLimit)
        let tracks = extra > 0 ? "\(shown) +\(extra) more" : shown
        return "\(project.name) (\(tracks))"
    }

    @ViewBuilder
    private func projectLink(_ project: PluginProjectReference) -> some View {
        let label = label(for: project)

        if let id = Int64(project.id) {
            Button(label) { onOpenProject(id) }
                .buttonStyle(.shelfLink)
                .multilineTextAlignment(.leading)
        } else {
            Text(label)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.text2)
        }
    }
}

#Preview("Missing on this Mac") {
    MissingPluginsPanel(
        rows: PluginsPreviewData.summary.needsAttentionRows,
        unknownCount: 1,
        onOpenProject: { _ in })
    .padding(20)
    .shelfTheme()
    .frame(width: 400)
}
