import ShelfCore
import SwiftUI

/// The Library screen (DESIGN.md §3.1): sidebar, filter bar, missing-samples banner, table,
/// detail panel. The window chrome — wordmark, section nav, search, scan status — belongs to
/// `RootView` and is not repeated here.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(BouncePlayer.self) private var player
    @Environment(BounceAnalysisStore.self) private var analysisStore
    @Environment(\.shelfWindowWidth) private var windowWidth

    @State private var sortOrder = [KeyPathComparator(\LibraryRow.lastModified, order: .reverse)]
    @State private var dismissedBannerScanID: Date?
    @State private var selection: Int64?
    @State private var thumbnails = LibraryThumbnailCache()

    private var rows: [LibraryRow] {
        model.visibleProjects.compactMap(LibraryRow.init).sorted(using: sortOrder)
    }

    var body: some View {
        HStack(spacing: 0) {
            LibrarySidebar()

            VStack(spacing: 0) {
                LibraryFilterBar(showsDetailsToggle: layout.showsDetailsToggle)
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
            // Narrow: the panel floats over the trailing edge of the table instead of taking
            // 400pt out of it. Squeezing the table again is the thing this is here to avoid.
            .overlay(alignment: .trailing) {
                if layout.showsPanelOverTheTable, let selected = selectedRow {
                    LibraryDetailPanel(row: selected)
                        .shadow(color: .black.opacity(0.45), radius: 16, x: -6, y: 0)
                        .transition(.move(edge: .trailing))
                }
            }

            if layout.showsPanelBesideTheTable, let selected = selectedRow {
                LibraryDetailPanel(row: selected)
            }
        }
        .background(ShelfColor.background)
        .animation(.easeOut(duration: 0.18), value: layout)
        .onChange(of: selection) { _, id in model.selectedProjectID = id }
        .task { if selection == nil { selection = rows.first?.id } }
        .task {
            thumbnails.connect(to: StoredPeaksThumbnailSource(store: model.database.library))
        }
        .onDisappear { thumbnails.stopRechecking() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if player.currentBounce != nil {
                BouncePlayerBar(player: player, store: analysisStore)
            }
        }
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

    private var layout: LibraryLayout {
        LibraryLayout(width: windowWidth, isPanelRevealed: model.isDetailPanelRevealed)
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
