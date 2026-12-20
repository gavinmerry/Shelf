import AppKit
import ShelfCore
import SwiftUI

/// The Library table (DESIGN.md §3.1).
///
/// A real `Table`, so sorting, resizing, keyboard navigation and selection are the system's.
/// The mockup's hand-rolled CSS grid and its static "Sorted by last modified" label are replaced
/// by sortable column headers.
struct LibraryTable: View {
    @Environment(AppModel.self) private var model

    let rows: [LibraryRow]
    @Binding var selection: Int64?
    @Binding var sortOrder: [KeyPathComparator<LibraryRow>]
    let onPlay: (LibraryRow) -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("") { row in
                PlayButton(accessibilityTitle: "Play bounce of \(row.name)") { onPlay(row) }
                    .disabled(row.bounceCount == 0)
                    .help(row.bounceCount > 0
                        ? "Play the newest bounce"
                        : "No bounce in this project yet")
            }
            .width(44)

            TableColumn("PROJECT", sortUsing: KeyPathComparator(\LibraryRow.name)) { row in
                VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
                    Text(row.name)
                        .shelfFont(.bodyEmphasis)
                        .foregroundStyle(ShelfColor.text)
                        .lineLimit(1)
                    Text(row.metaLine)
                        .shelfFont(.small)
                        .foregroundStyle(ShelfColor.muted)
                        .lineLimit(1)
                }
                .padding(.vertical, ShelfMetrics.Spacing.s)
            }
            .width(min: 180, ideal: 280)

            TableColumn("STATUS", sortUsing: KeyPathComparator(\LibraryRow.status.sortIndex)) { row in
                StatusPill(row.shelfStatus)
            }
            .width(110)

            TableColumn("BPM", sortUsing: KeyPathComparator(\LibraryRow.tempo)) { row in
                Text(row.bpmText)
                    .shelfFont(.mono(.body))
                    .foregroundStyle(row.tempo == nil ? ShelfColor.muted : ShelfColor.text)
            }
            .width(70)

            TableColumn("KEY", sortUsing: KeyPathComparator(\LibraryRow.keyName)) { row in
                Text(row.keyText)
                    .shelfFont(.mono(.body))
                    .foregroundStyle(row.keyName == nil ? ShelfColor.muted : ShelfColor.text)
            }
            .width(80)

            TableColumn("LENGTH", sortUsing: KeyPathComparator(\LibraryRow.lengthSortKey)) { row in
                Text(row.lengthText)
                    .shelfFont(row.isSessionIdea ? .small : .mono(.body))
                    .foregroundStyle(row.isSessionIdea ? ShelfColor.muted : ShelfColor.text)
                    .lineLimit(1)
            }
            .width(min: 150, ideal: 180)

            TableColumn("SAMPLES", sortUsing: KeyPathComparator(\LibraryRow.missingSampleCount)) { row in
                HealthBadge(row.samplesHealth, style: .plain)
            }
            .width(130)

            TableColumn("BACKUP") { _ in
                Text(ShelfGlyph.emDash)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .help("Backups arrive in Phase 2")
            }
            .width(120)
        }
        .tableStyle(.inset)
        // The table has to hold focus for the arrow keys to walk the list. Without this the
        // sidebar takes the focus ring and a click selects a row but leaves the keyboard behind.
        .focused($isFocused)
        .defaultFocus($isFocused, true)
        .onChange(of: selection) { _, _ in isFocused = true }
        .scrollContentBackground(.hidden)
        .background(ShelfColor.background)
    }

    @ViewBuilder
    private func menu(for ids: Set<Int64>) -> some View {
        if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
            Button("Open project page") { model.openProject(id: id) }
            Divider()
            Button("Open in Live") { LibraryActions.openInLive(row) }
                .disabled(row.currentSetURL == nil)
            Button("Show in Finder") { LibraryActions.showInFinder(row) }
            Button("Copy path") { LibraryActions.copyPath(row) }
        }
    }
}

/// Side effects the Library screen performs on the user's files. All of them are read-only:
/// Shelf opens and reveals, and never writes into a project folder (DESIGN.md §1).
enum LibraryActions {
    static func openInLive(_ row: LibraryRow) {
        guard let url = row.currentSetURL else { return }
        NSWorkspace.shared.open(url)
    }

    static func showInFinder(_ row: LibraryRow) {
        if let set = row.currentSetURL {
            NSWorkspace.shared.activateFileViewerSelecting([set])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([row.folderURL])
        }
    }

    static func copyPath(_ row: LibraryRow) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(row.folderPath, forType: .string)
    }
}
