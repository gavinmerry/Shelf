import ShelfCore
import SwiftUI

/// The filter row above the table (DESIGN.md §3.1).
///
/// The mockup's chips are real pull-down menus here, and its static "Sorted by last modified"
/// label is gone: the table's own column headers do the sorting.
struct LibraryFilterBar: View {
    @Environment(AppModel.self) private var model

    private var showsSearch: Bool {
        LibraryLayout.movesSearchToFilterBar(contentWidth: model.libraryContentWidth)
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
            if showsSearch {
                ShelfSearchField(
                    text: $model.searchText,
                    prompt: "Search projects\(ShelfGlyph.ellipsis)",
                    label: "Search",
                    height: ShelfMetrics.Height.chip,
                    focusRequests: model.searchFocusRequests)
                .frame(minWidth: 180, idealWidth: 240, maxWidth: 300)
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
        }
        .padding(.horizontal, ShelfMetrics.Padding.screen)
        .padding(.vertical, ShelfMetrics.Spacing.xl)
    }
}
