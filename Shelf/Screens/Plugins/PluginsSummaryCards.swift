import ShelfCore
import SwiftUI

/// The four summary cards (DESIGN.md §3.4). Every figure comes straight off
/// `PluginLibrarySummary`; nothing is counted here.
struct PluginsSummaryCards: View {
    let summary: PluginLibrarySummary

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 10, alignment: .leading)]

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            ShelfStatTile(
                label: "Installed",
                value: ShelfFormat.count(summary.installedProductCount),
                detail: installedDetail,
                valueSize: .headline,
                surface: .card)

            ShelfStatTile(
                label: "Used in projects",
                value: ShelfFormat.count(summary.usedProductCount),
                detail: summary.usedSubtitle,
                valueSize: .headline,
                surface: .card)

            ShelfStatTile(
                label: "Missing",
                value: ShelfFormat.count(summary.missingCount),
                detail: "used but not installed",
                valueSize: .headline,
                valueColor: summary.missingCount > 0 ? ShelfColor.danger.foreground : ShelfColor.text,
                surface: .card)

            ShelfStatTile(
                label: "Never used",
                value: ShelfFormat.count(summary.neverUsedCount),
                detail: "installed, in no project",
                valueSize: .headline,
                surface: .card)
        }
    }

    /// "VST3 41 · AU 52 · VST2 18". The products count is lower than the sum: one plugin
    /// usually ships as both an AU and a VST3.
    private var installedDetail: String {
        let subtitle = summary.installedSubtitle
        return subtitle.isEmpty ? "no plugin folders read yet" : subtitle
    }
}

#Preview("Summary cards") {
    PluginsSummaryCards(summary: PluginsPreviewData.summary)
        .padding(20)
        .shelfTheme()
        .frame(width: 900)
}
