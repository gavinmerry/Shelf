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
    let thumbnails: LibraryThumbnailCache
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
            .width(LibraryLayout.Column.play)

            // Next to the play button, because it previews the bounce that button plays.
            TableColumn("BOUNCE") { row in
                LibraryThumbnailCell(row: row, cache: thumbnails)
            }
            .width(LibraryLayout.Column.bounce)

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
            .width(min: LibraryLayout.Column.projectMinimum, ideal: LibraryLayout.Column.projectIdeal)

            TableColumn("STATUS", sortUsing: KeyPathComparator(\LibraryRow.status.sortIndex)) { row in
                StatusPill(row.shelfStatus)
            }
            .width(LibraryLayout.Column.status)

            TableColumn("BPM", sortUsing: KeyPathComparator(\LibraryRow.tempo)) { row in
                Text(row.bpmText)
                    .shelfFont(.mono(.body))
                    .foregroundStyle(row.tempo == nil ? ShelfColor.muted : ShelfColor.text)
            }
            .width(LibraryLayout.Column.bpm)

            TableColumn("KEY", sortUsing: KeyPathComparator(\LibraryRow.keyName)) { row in
                Text(row.keyText)
                    .shelfFont(.mono(.body))
                    .foregroundStyle(row.keyName == nil ? ShelfColor.muted : ShelfColor.text)
            }
            .width(LibraryLayout.Column.key)

            TableColumn("LENGTH", sortUsing: KeyPathComparator(\LibraryRow.lengthSortKey)) { row in
                Text(row.lengthText)
                    .shelfFont(row.isSessionIdea ? .small : .mono(.body))
                    .foregroundStyle(row.isSessionIdea ? ShelfColor.muted : ShelfColor.text)
                    .lineLimit(1)
            }
            .width(min: LibraryLayout.Column.lengthMinimum, ideal: LibraryLayout.Column.lengthIdeal)

            TableColumn("SAMPLES", sortUsing: KeyPathComparator(\LibraryRow.missingSampleCount)) { row in
                HealthBadge(row.samplesHealth, style: .plain)
            }
            .width(LibraryLayout.Column.samples)

            TableColumn("BACKUP") { row in
                backupCell(row)
            }
            .width(LibraryLayout.Column.backup)
        }
        .tableStyle(.inset)
        // One modifier for both of the row's ways in. `primaryAction` is SwiftUI's double-click
        // — and Return on a focused table — and like the menu it is handed the selection rather
        // than the clicked row, which is why both take a `Set<Int64>`. The play button in the
        // first column keeps its own clicks: a `Button` consumes the hit before the row sees it.
        .contextMenu(forSelectionType: Int64.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            if let id = ids.first { model.openProject(id: id) }
        }
        // The table has to hold focus for the arrow keys to walk the list. Without this the
        // sidebar takes the focus ring and a click selects a row but leaves the keyboard behind.
        .focused($isFocused)
        .defaultFocus($isFocused, true)
        .onChange(of: selection) { _, _ in isFocused = true }
        .scrollContentBackground(.hidden)
        .background(ShelfColor.background)
    }

    /// The BACKUP column (DESIGN.md §3.1, GitHub #59).
    ///
    /// A dash while the facts are still being read, not "Never": the two look the same to a
    /// reader and mean opposite things, and a library that flashed red on every launch before
    /// settling would be the kind of false alarm principle 7 exists to prevent.
    @ViewBuilder
    private func backupCell(_ row: LibraryRow) -> some View {
        if let state = model.backupState(projectID: row.id) {
            Text(BackupText.backupColumn(state))
                .shelfFont(.small)
                .foregroundStyle(backupColour(state))
                .lineLimit(1)
                .help(BackupText.backupColumnHelp(state))
        } else {
            Text(ShelfGlyph.emDash)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .help("Shelf has not worked out this project\(ShelfGlyph.apostrophe)s backup state yet.")
        }
    }

    /// Red for never, amber for changed (DESIGN.md §2's tokens). A confirmed time is not news, so
    /// it is drawn as muted as the dash — only the two states that need acting on get a colour.
    private func backupColour(_ state: BackupChangeState) -> Color {
        switch state {
        case .neverBackedUp: ShelfColor.danger.foreground
        case .changed: ShelfColor.warning.foreground
        case .archived, .backedUp: ShelfColor.muted
        }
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

/// One row's waveform preview.
///
/// The thumbnail is loaded when the cell appears rather than for the whole library up front, so
/// scrolling 211 projects costs what is on screen. It is kept in the cell's own state so that one
/// row's thumbnail arriving does not redraw the others.
private struct LibraryThumbnailCell: View {
    let row: LibraryRow
    let cache: LibraryThumbnailCache

    @State private var thumbnail: LibraryThumbnail?

    var body: some View {
        LibraryWaveformThumbnail(envelope: thumbnail?.envelope, projectName: row.name)
            .task(id: Key(projectID: row.id, generation: cache.generation)) {
                // The table reuses cells, so start from what is known about *this* project
                // rather than leaving the last one's waveform on screen.
                thumbnail = cache.known(projectID: row.id)
                if case .ready = thumbnail { return }
                let loaded = await cache.thumbnail(for: row)
                guard !Task.isCancelled else { return }
                thumbnail = loaded
            }
    }

    /// Re-runs the load when the row changes, and when the cache drops the entries that found
    /// nothing — which is how thumbnails appear behind a first import that is still analysing.
    private struct Key: Equatable {
        let projectID: Int64
        let generation: Int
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
