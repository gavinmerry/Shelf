import ShelfCore
import SwiftUI

/// The **Snapshots** timeline for the selected project (DESIGN.md §3.3).
///
/// Nothing here invents a row. Until a backup has actually run, the panel says so — a timeline
/// showing plausible-looking history for a project that has never been backed up would be the
/// worst possible lie for this screen to tell.
struct SnapshotsPanel: View {
    let projectName: String?
    let snapshots: [SnapshotRecord]
    let hasDestination: Bool

    var body: some View {
        ShelfPanel(title, subtitle: subtitle) {
            if snapshots.isEmpty {
                emptyState
            } else {
                ForEach(snapshots) { snapshot in
                    SnapshotRow(snapshot: snapshot)
                }
                Text(BackupText.restoreFootnote)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var title: String {
        guard let projectName else { return "Snapshots" }
        return "Snapshots · \(projectName)"
    }

    private var subtitle: String? {
        snapshots.isEmpty ? nil : BackupText.deduplicationNote
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
            Text(hasDestination
                ? BackupText.neverRun
                : "Add a destination above, and Shelf can start keeping snapshots.")
                .shelfFont(.body)
                .foregroundStyle(ShelfColor.text2)
            Text("Nothing has been copied anywhere yet.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SnapshotRow: View {
    let snapshot: SnapshotRecord

    var body: some View {
        HStack(alignment: .top, spacing: ShelfMetrics.Spacing.l) {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
                Text(BackupText.timelineStamp(snapshot.createdAt))
                    .shelfFont(.bodyEmphasis)
                    .foregroundStyle(ShelfColor.text)
                HStack(spacing: ShelfMetrics.Spacing.s) {
                    Text(BackupText.files(snapshot.fileCount))
                    Text(ShelfGlyph.middot)
                    Text(BackupText.bytesAdded(snapshot.bytesAdded))
                }
                .shelfFont(.mono(.micro))
                .foregroundStyle(ShelfColor.muted)
            }
            Spacer(minLength: ShelfMetrics.Spacing.m)
            if snapshot.verifiedAt != nil {
                Text("Verified")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.ok.foreground)
                    .accessibilityLabel("This snapshot was checked against its checksums")
            }
        }
        .padding(.vertical, ShelfMetrics.Spacing.s)
    }
}
