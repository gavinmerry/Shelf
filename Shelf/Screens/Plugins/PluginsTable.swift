import AppKit
import ShelfCore
import SwiftUI

/// The Plugins table (DESIGN.md §3.4).
///
/// A real `Table`: the mockup's static "Sorted by most used" label becomes sortable column
/// headers, and the grid becomes resizable columns with keyboard navigation.
struct PluginsTable: View {
    let rows: [PluginTableRow]
    @Binding var selection: PluginTableRow.ID?
    @Binding var sortOrder: [KeyPathComparator<PluginTableRow>]

    var body: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("PLUGIN", sortUsing: KeyPathComparator(\PluginTableRow.nameSort)) { row in
                nameCell(row)
            }
            .width(min: 170, ideal: 240)

            TableColumn("MAKER", sortUsing: KeyPathComparator(\PluginTableRow.makerSort)) { row in
                Text(row.maker)
                    .shelfFont(.body)
                    .foregroundStyle(row.hasMaker ? ShelfColor.text2 : ShelfColor.muted)
                    .lineLimit(1)
                    .help(row.hasMaker ? row.maker : "This bundle records no vendor.")
            }
            .width(min: 110, ideal: 150)

            TableColumn("FORMATS", sortUsing: KeyPathComparator(\PluginTableRow.formatsSort)) { row in
                Text(row.formats)
                    .shelfNumeric(.small)
                    .foregroundStyle(row.formats == PluginFormatLabel.none
                        ? ShelfColor.muted
                        : ShelfColor.text2)
                    .help(row.formats == PluginFormatLabel.none
                        ? "Nothing matching this plugin is installed, so there is no format to report."
                        : "Installed on this Mac as \(row.formats).")
            }
            .width(min: 100, ideal: 120)

            TableColumn("PROJECTS", sortUsing: KeyPathComparator(\PluginTableRow.projectCount)) { row in
                PluginUsageBar(count: row.projectCount, fraction: row.usageFraction)
            }
            .width(min: 110, ideal: 130)

            TableColumn("LAST USED", sortUsing: KeyPathComparator(\PluginTableRow.lastUsedSort, order: .reverse)) { row in
                Text(row.lastUsedText)
                    .shelfFont(.small)
                    .foregroundStyle(row.projectCount == 0 ? ShelfColor.muted : ShelfColor.text2)
                    .lineLimit(1)
            }
            .width(min: 90, ideal: 110)

            TableColumn("STATUS", sortUsing: KeyPathComparator(\PluginTableRow.statusSort)) { row in
                statusCell(row)
            }
            .width(min: 100, ideal: 120)
        }
        .tableStyle(.inset)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: PluginTableRow.ID.self) { ids in
            menu(for: ids)
        }
    }

    @ViewBuilder
    private func nameCell(_ row: PluginTableRow) -> some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
            Text(row.name)
                .shelfFont(.bodyEmphasis)
                .foregroundStyle(ShelfColor.text)
                .lineLimit(1)
            if let kind = row.kindLabel {
                Text(kind)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, ShelfMetrics.Spacing.s)
    }

    @ViewBuilder
    private func statusCell(_ row: PluginTableRow) -> some View {
        Group {
            if let health = row.health {
                HealthBadge(health, style: .filled)
            } else {
                Text(ShelfGlyph.emDash)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
            }
        }
        .help(row.statusHelp ?? "")
    }

    @ViewBuilder
    private func menu(for ids: Set<PluginTableRow.ID>) -> some View {
        if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
            Button("Copy name") { PluginsActions.copy(row.name) }
            Button("Show in Finder") { PluginsActions.showInFinder(row.plugin.bundlePaths) }
                .disabled(row.plugin.bundlePaths.isEmpty)
        }
    }
}

/// The mockup's count-plus-bar cell. The bar is scaled against the busiest plugin in the
/// current filter, not a hard-coded maximum.
struct PluginUsageBar: View {
    let count: Int
    let fraction: Double

    var body: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            Text(ShelfFormat.count(count))
                .shelfNumeric(.body)
                .foregroundStyle(count == 0 ? ShelfColor.muted : ShelfColor.text)
                .frame(width: 24, alignment: .trailing)

            ZStack(alignment: .leading) {
                Capsule().fill(ShelfColor.meterTrack)
                GeometryReader { geometry in
                    Capsule()
                        .fill(ShelfColor.accent)
                        .frame(width: max(0, geometry.size.width * fraction))
                }
            }
            .frame(height: 4)
            .opacity(count == 0 ? 0 : 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count == 1 ? "1 project" : "\(count) projects")
    }
}

/// Side effects the Plugins screen performs. Both are read-only.
enum PluginsActions {
    static func showInFinder(_ paths: [String]) {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

#Preview("Plugins table") {
    PluginsTablePreview()
        .shelfTheme()
        .frame(width: 820, height: 360)
}

private struct PluginsTablePreview: View {
    @State private var selection: PluginTableRow.ID?
    @State private var sortOrder = [KeyPathComparator(\PluginTableRow.projectCount, order: .reverse)]

    var body: some View {
        PluginsTable(
            rows: PluginsPreviewData.summary.tableRows(filter: .all, search: ""),
            selection: $selection,
            sortOrder: $sortOrder)
    }
}
