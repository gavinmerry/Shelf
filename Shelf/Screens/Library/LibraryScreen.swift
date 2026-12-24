import ShelfCore
import SwiftUI

/// The Library screen (DESIGN.md §3.1): sidebar, filter bar, missing-samples banner, table,
/// detail panel. The window chrome — wordmark, section nav, search, scan status — and the player
/// bar along the bottom belong to `RootView` and are not repeated here.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(BouncePlayer.self) private var player

    @State private var sortOrder = [KeyPathComparator(\LibraryRow.lastModified, order: .reverse)]
    @State private var dismissedBannerScanID: Date?
    @State private var selection: Int64?
    @State private var thumbnails = LibraryThumbnailCache()

    private var rows: [LibraryRow] {
        model.visibleProjects.compactMap(LibraryRow.init).sorted(using: sortOrder)
    }

    var body: some View {
        // The screen measures itself and tells the model, because the *window toolbar* has to
        // react to the same width — search moves into the filter bar when there is no room for it
        // up there — and the toolbar is attached in `RootView`, outside any screen (GitHub #2).
        layout
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { model.setLibraryContentWidth(proxy.size.width) }
                        .onChange(of: proxy.size.width) { _, width in
                            model.setLibraryContentWidth(width)
                        }
                }
            }
    }

    private var layout: some View {
        HStack(spacing: 0) {
            LibrarySidebar()

            VStack(spacing: 0) {
                LibraryFilterBar()
                Divider().overlay(ShelfColor.border)

                if let banner = bannerSubject {
                    MissingSamplesBanner(row: banner, onDismiss: dismissBanner)
                        .padding(.horizontal, ShelfMetrics.Padding.screen)
                        .padding(.top, ShelfMetrics.Spacing.xl)
                        .padding(.bottom, ShelfMetrics.Spacing.xl)
                }

                if rows.isEmpty {
                    emptyState
                } else {
                    LibraryTable(
                        rows: rows,
                        thumbnails: thumbnails,
                        selection: $selection,
                        sortOrder: $sortOrder,
                        onPlay: play)
                }
            }
            .frame(maxWidth: .infinity)

            // Below the breakpoint the panel comes off the screen rather than being cut off, and
            // comes back on a toggle — pushing the table narrower rather than floating over it, so
            // the rows underneath stay clickable.
            if let selected = selectedRow, showsDetailPanel {
                LibraryDetailPanel(row: selected)
            }
        }
        .background(ShelfColor.background)
        // Widening the window has to put the panel back on its own: otherwise the toggle is a
        // hidden mode that silently keeps it hidden on a window that has room for it.
        .onChange(of: model.libraryIsNarrow) { _, isNarrow in
            if !isNarrow { model.showsDetailPanelWhenNarrow = false }
        }
        .onChange(of: selection) { _, id in model.selectedProjectID = id }
        .task { if selection == nil { selection = rows.first?.id } }
        .task {
            thumbnails.connect(to: StoredPeaksThumbnailSource(store: model.database.library))
        }
        .onDisappear { thumbnails.stopRechecking() }
    }

    /// The panel is on unless the window is too narrow for it and the user has not asked for it.
    private var showsDetailPanel: Bool {
        !model.libraryIsNarrow || model.showsDetailPanelWhenNarrow
    }

    /// The row play button: load that project's newest bounce, or toggle if it is already loaded.
    private func play(_ row: LibraryRow) {
        Task {
            guard let newest = try? await model.database.library
                .bounces(projectID: row.id)
                .max(by: { $0.mtime < $1.mtime })
            else { return }
            let url = URL(fileURLWithPath: newest.path)
            if player.currentBounce == url {
                player.togglePlayPause()
            } else {
                player.load(url)
                player.play()
            }
        }
    }

    private var selectedRow: LibraryRow? {
        guard let id = selection else { return nil }
        return rows.first { $0.id == id }
    }

    /// The banner names one project; the worst offender is the most useful one to name.
    /// Dismissal lasts until the next scan, so it is keyed on when the last scan finished.
    private var bannerSubject: LibraryRow? {
        guard dismissedBannerScanID != (model.lastScanFinishedAt ?? .distantPast) else { return nil }
        return model.projects
            .compactMap(LibraryRow.init)
            .filter { $0.missingSampleCount > 0 }
            .max { $0.missingSampleCount < $1.missingSampleCount }
    }

    private func dismissBanner() {
        dismissedBannerScanID = model.lastScanFinishedAt ?? .distantPast
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.projects.isEmpty {
            EmptyStateView(
                symbol: "square.stack.3d.up",
                title: "No projects yet",
                message: model.canScan
                    ? "Scan your library folders to find your Ableton projects."
                    : "Add a library folder in Settings to get started.",
                actionTitle: model.canScan ? "Rescan" : nil,
                action: model.canScan ? { model.rescan() } : nil)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(
                symbol: "line.3.horizontal.decrease.circle",
                title: "Nothing matches",
                message: model.libraryFilter.isPhaseTwo
                    ? "Backups arrive in Phase 2, so nothing lands here yet."
                    : "No project matches this filter and search.")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
