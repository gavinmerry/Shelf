import ShelfCore
import SwiftUI

/// The Plugins screen (DESIGN.md §3.4).
///
/// Owns the load: the installed-plugin scan walks several hundred bundles, so it runs in a
/// `.task` and the whole screen renders from the one aggregated summary it produces.
struct PluginsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var loader = PluginsLoader()

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ShelfColor.background)
            .task(id: refreshKey) {
                await loader.refresh(database: model.database, projects: model.projects)
            }
    }

    /// Re-reads plugin use when the library changes, reusing the cached folder scan.
    private var refreshKey: RefreshKey {
        RefreshKey(projectCount: model.projects.count, lastScan: model.lastScanFinishedAt)
    }

    private struct RefreshKey: Equatable {
        let projectCount: Int
        let lastScan: Date?
    }

    @ViewBuilder
    private var content: some View {
        if let summary = loader.summary {
            if summary.rows.isEmpty, summary.installedProductCount == 0 {
                emptyState
            } else {
                PluginsScreenContent(
                    summary: summary,
                    search: model.searchText,
                    subtitle: subtitle,
                    isBusy: loader.isLoading,
                    onRecheck: recheck,
                    onOpenProject: { model.openProject(id: $0) })
            }
        } else {
            loadingState
        }
    }

    private var loadingState: some View {
        VStack(spacing: ShelfMetrics.Spacing.l) {
            ProgressView().controlSize(.small)
            Text("Reading your plugin folders\(ShelfGlyph.ellipsis)")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        EmptyStateView(
            symbol: ShelfTab.plugins.symbol,
            title: "No plugins to show yet",
            message: "Shelf found no plugins in your sets, and none in this Mac\(ShelfGlyph.apostrophe)s "
                + "plugin folders. Scan your library and this fills in.",
            actionTitle: model.canScan ? "Rescan" : nil,
            action: model.canScan ? { model.rescan() } : nil)
    }

    /// Verbatim from the mockup, with a real timestamp instead of its fixed one.
    private var subtitle: String {
        let opening = "What\(ShelfGlyph.apostrophe)s installed on this Mac, and which projects use what."
        guard let checked = loader.lastCheckedAt else { return opening }
        return "\(opening) Last checked \(PluginDateText.lastChecked(checked))."
    }

    private func recheck() {
        Task { await loader.recheck(database: model.database, projects: model.projects) }
    }
}

/// The screen with no dependency on `AppModel`, so it previews from a plain summary.
struct PluginsScreenContent: View {
    let summary: PluginLibrarySummary
    let search: String
    let subtitle: String
    let isBusy: Bool
    let onRecheck: () -> Void
    let onOpenProject: (Int64) -> Void

    @State private var filter: PluginRowFilter = .all
    @State private var selection: PluginTableRow.ID?
    @State private var sortOrder = [KeyPathComparator(\PluginTableRow.projectCount, order: .reverse)]

    private var rows: [PluginTableRow] {
        summary.tableRows(filter: filter, search: search).sorted(using: sortOrder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
            titleRow
            PluginsSummaryCards(summary: summary)
            columns
        }
        .padding(ShelfMetrics.Padding.screen)
        .frame(maxWidth: ShelfMetrics.Width.contentColumn, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var titleRow: some View {
        HStack(alignment: .bottom, spacing: ShelfMetrics.Spacing.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Plugins")
                    .shelfFont(.screenHeadline)
                    .foregroundStyle(ShelfColor.text)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if isBusy {
                ProgressView().controlSize(.small)
            }
            Button("Re-check plugin folders", action: onRecheck)
                .buttonStyle(.shelfSecondary)
                .disabled(isBusy)
        }
    }

    private var columns: some View {
        HStack(alignment: .top, spacing: ShelfMetrics.Spacing.group) {
            tableCard
            rail
        }
        .frame(maxHeight: .infinity)
    }

    private var tableCard: some View {
        ShelfCard(.panel) {
            tableHeader
            if rows.isEmpty {
                emptyTable
            } else {
                PluginsTable(rows: rows, selection: $selection, sortOrder: $sortOrder)
                    .frame(minHeight: 240)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var tableHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: ShelfMetrics.Spacing.l) {
            Text("All plugins")
                .shelfFont(.sectionHeading)
                .foregroundStyle(ShelfColor.text)
                .accessibilityAddTraits(.isHeader)

            Picker("Filter", selection: $filter) {
                ForEach(PluginRowFilter.allCases, id: \.self) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Spacer(minLength: 0)

            (Text(ShelfFormat.count(rows.count)).shelfNumeric(.small)
                + Text(" shown").shelfFont(.small))
                .foregroundStyle(ShelfColor.muted)
        }
    }

    private var emptyTable: some View {
        EmptyStateView(
            symbol: "line.3.horizontal.decrease.circle",
            title: "Nothing matches",
            message: emptyMessage)
        .frame(minHeight: 200)
    }

    private var emptyMessage: String {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            return "No plugin matches \(ShelfGlyph.leftQuote)\(query)\(ShelfGlyph.rightQuote) in this filter."
        }
        switch filter {
        case .missing:
            return "Nothing is missing: every plugin your sets use is installed on this Mac."
        case .neverUsed:
            return "Every plugin on this Mac appears in at least one project."
        default:
            return "No plugin matches this filter."
        }
    }

    private var rail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
                MissingPluginsPanel(
                    rows: summary.needsAttentionRows,
                    unknownCount: summary.unknownCount,
                    onOpenProject: onOpenProject)
                NeverUsedPluginsPanel(products: summary.neverUsed)
            }
        }
        .scrollIndicators(.automatic)
        .frame(width: 380)
    }
}

#Preview("Plugins") {
    PluginsScreenContent(
        summary: PluginsPreviewData.summary,
        search: "",
        subtitle: "What\(ShelfGlyph.apostrophe)s installed on this Mac, and which projects use what. "
            + "Last checked today 08:50.",
        isBusy: false,
        onRecheck: {},
        onOpenProject: { _ in })
    .shelfTheme()
    .frame(width: 1180, height: 720)
}
