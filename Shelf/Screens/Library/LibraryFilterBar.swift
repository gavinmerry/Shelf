import ShelfCore
import SwiftUI

/// The filter row above the table (DESIGN.md §3.1).
///
/// The mockup's chips are real pull-down menus here, and its static "Sorted by last modified"
/// label is gone: the table's own column headers do the sorting.
struct LibraryFilterBar: View {
    @Environment(AppModel.self) private var model

    /// Only on a window too narrow to keep the detail panel beside the table. On a wide one the
    /// panel is already there and a button to show it would be a button that does nothing.
    var showsDetailsToggle = false

    var body: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            Text(model.libraryFilter.screenTitle)
                .shelfFont(.screenTitle)
                .foregroundStyle(ShelfColor.text)

            Text(ShelfFormat.count(model.visibleProjects.count))
                .shelfFont(.mono(.small))
                .foregroundStyle(ShelfColor.muted)

            Spacer(minLength: ShelfMetrics.Spacing.l)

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

            if showsDetailsToggle {
                Button {
                    model.toggleDetailPanel()
                } label: {
                    Label("Details", systemImage: "sidebar.trailing")
                }
                .buttonStyle(.shelf(model.isDetailPanelRevealed ? .primary : .secondary))
                .accessibilityAddTraits(model.isDetailPanelRevealed ? [.isSelected] : [])
                .help(model.isDetailPanelRevealed
                    ? "Hide the selected project's details"
                    : "Show the selected project's details")
            }
        }
        .padding(.horizontal, ShelfMetrics.Padding.screen)
        .padding(.vertical, ShelfMetrics.Spacing.xl)
    }
}
