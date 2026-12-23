import ShelfCore
import SwiftUI

/// Backups & health (DESIGN.md §3.3).
///
/// Three columns in the mockup. They **collapse rather than clip** on a narrow window: the
/// library screen shipped with exactly that bug (issue #2), so the columns here fall into a
/// single scrolling stack below a threshold instead of being cut off.
struct BackupsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var loader = BackupsLoader()

    /// Below this the three columns cannot hold their content side by side.
    private static let threeColumnWidth: CGFloat = 1_020

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                columns(isWide: proxy.size.width >= Self.threeColumnWidth)
                    .padding(ShelfMetrics.Padding.screen)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ShelfColor.background)
        }
        .task(id: refreshKey) {
            await loader.refresh(database: model.database, selectedProjectID: selectedProjectID)
        }
        .onDisappear { loader.cancelProbes() }
    }

    private var selectedProjectID: Int64? {
        model.projects.first?.project.id
    }

    private var refreshKey: RefreshKey {
        RefreshKey(
            projectCount: model.projects.count,
            lastScan: model.lastScanFinishedAt,
            selected: selectedProjectID)
    }

    private struct RefreshKey: Equatable {
        let projectCount: Int
        let lastScan: Date?
        let selected: Int64?
    }

    @ViewBuilder
    private func columns(isWide: Bool) -> some View {
        if isWide {
            HStack(alignment: .top, spacing: ShelfMetrics.Spacing.group) {
                VStack(spacing: ShelfMetrics.Spacing.group) {
                    destinations
                    rules
                }
                .frame(maxWidth: 320, alignment: .top)

                snapshots.frame(maxWidth: .infinity, alignment: .top)

                health.frame(maxWidth: 320, alignment: .top)
            }
        } else {
            VStack(spacing: ShelfMetrics.Spacing.group) {
                destinations
                snapshots
                health
                rules
            }
        }
    }

    private var destinations: some View {
        DestinationsPanel(
            destinations: loader.destinations,
            status: { loader.status(for: $0) },
            schedule: loader.schedule,
            onChanged: { Task { await reload() } })
    }

    private var rules: some View {
        BackupRulesPanel(
            database: model.database,
            onChanged: { Task { await reload() } })
    }

    private var snapshots: some View {
        SnapshotsPanel(
            projectName: loader.selectedProjectName,
            snapshots: loader.snapshots,
            hasDestination: !loader.destinations.isEmpty)
    }

    private var health: some View {
        ProjectHealthPanel(
            report: loader.health,
            onOpenProject: { model.openProject(id: $0) })
    }

    private func reload() async {
        await loader.refresh(database: model.database, selectedProjectID: selectedProjectID)
    }
}
