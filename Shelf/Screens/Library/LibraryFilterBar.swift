import ShelfCore
import SwiftUI

/// The filter row above the table (DESIGN.md §3.1).
///
/// The mockup's chips are real pull-down menus here, and its static "Sorted by last modified"
/// label is gone: the table's own column headers do the sorting.
struct LibraryFilterBar: View {
    @Environment(AppModel.self) private var model
    /// Only read when the window is narrow enough for Back up to live here. Optional because the
    /// previews have no runner behind them, and a filter bar that trapped in a preview would be
    /// unpreviewable for the sake of a button that is not even shown at preview widths.
    @Environment(BackupRunner.self) private var runner: BackupRunner?

    /// True when the window is too narrow for the toolbar to hold the Library's own items, so
    /// they live here instead (GitHub #2, #78).
    private var carriesToolbarItems: Bool {
        LibraryLayout.movesToolbarItemsToFilterBar(contentWidth: model.libraryContentWidth)
    }

    var body: some View {
        @Bindable var model = model

        HStack(spacing: ShelfMetrics.Spacing.m) {
            Text(model.libraryFilter.screenTitle)
                .shelfFont(.screenTitle)
                .foregroundStyle(ShelfColor.text)

            Text(ShelfFormat.count(model.visibleProjects.count))
                .shelfFont(.mono(.small))
                .foregroundStyle(ShelfColor.muted)

            Spacer(minLength: ShelfMetrics.Spacing.l)

            // Search lands here when the window is too narrow for the toolbar to hold it, rather
            // than folding into macOS's `»` overflow menu (GitHub #2). Same binding and same focus
            // counter, so `/` and Edit ▸ Find reach it in either position.
            if carriesToolbarItems {
                ShelfSearchField(
                    text: $model.searchText,
                    prompt: "Search projects\(ShelfGlyph.ellipsis)",
                    label: "Search",
                    height: ShelfMetrics.Height.chip,
                    focusRequests: model.searchFocusRequests)
                .frame(minWidth: 180, idealWidth: 240, maxWidth: 300)
            }

            if carriesToolbarItems {
                ScanToolbarStatus()
            }

            Button {
                model.rescan()
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.shelf(.secondary))
            .disabled(!model.canScan)
            .help(model.canScan
                ? "Look for new and changed sets"
                : "Add a library folder before scanning")

            // After Rescan, so the row reads scan-then-back-up, and secondary rather than
            // primary: beside the filter chips a filled accent button would shout.
            if carriesToolbarItems, let runner {
                BackUpButton(model: model, backups: runner, isProminent: false)
            }
        }
        .padding(.horizontal, ShelfMetrics.Padding.screen)
        .padding(.vertical, ShelfMetrics.Spacing.xl)
    }
}
