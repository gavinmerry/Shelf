import ShelfCore
import SwiftUI

/// "Set versions" (DESIGN.md §3.2, §4.5): every `.als` Shelf has indexed for this project,
/// newest first, each with a one-line "what changed".
///
/// Ordering comes from the timestamp in the `Backup/` file name, never the set name: Live
/// names a backup after whatever the set was called at the time, so the fixture's four
/// backups are all "post_ben_ufo" while the set is "Triple Point - UKG Idea 2".
struct ProjectVersionsPanel: View {
    /// How many rows the panel shows before the rest are counted in the footer.
    static let visibleLimit = 8

    let detail: ProjectDetail

    private var shown: [SetVersion] { Array(detail.versions.prefix(Self.visibleLimit)) }
    private var hiddenCount: Int { max(0, detail.versions.count - shown.count) }

    var body: some View {
        ShelfPanel("Set versions") {
            if !detail.isLoaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if detail.versions.isEmpty {
                Text("Shelf has not indexed a set in this project yet.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
            } else {
                list
            }
            footer
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, version in
                if index > 0 { ShelfDivider() }
                row(version)
            }
        }
    }

    private func row(_ version: SetVersion) -> some View {
        ShelfStatRow(
            label: version.fileName,
            value: version.savedAt.map { ProjectDateText.stamp($0) } ?? ShelfGlyph.emDash,
            detail: subtitle(for: version),
            valueColor: ShelfColor.muted,
            isNumeric: false)
        .padding(.vertical, ShelfMetrics.Spacing.s)
    }

    private func subtitle(for version: SetVersion) -> String? {
        let text = ShelfFormat.joined([version.isCurrent ? "Current" : "", version.summary ?? ""])
        return text.isEmpty ? nil : text
    }

    @ViewBuilder
    private var footer: some View {
        if detail.isLoaded {
            if hiddenCount > 0 {
                note("Plus \(hiddenCount) older \(hiddenCount == 1 ? "save" : "saves") in Live\(ShelfGlyph.apostrophe)s Backup folder")
            }
            if detail.skipsLiveBackupFolders {
                note("Live\(ShelfGlyph.apostrophe)s Backup folder is skipped in Settings, so its auto-saves are not listed here.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .shelfFont(.small)
            .foregroundStyle(ShelfColor.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Preview-only: the fixture's own history, so the diff wording can be eyeballed. Never used
/// by the running app, which has no placeholder data anywhere.
extension ProjectDetail {
    static func fixtureVersionsPreview() -> ProjectDetail {
        let versions = [
            SetVersion(
                id: 5, fileName: "Triple Point - UKG Idea 2.als", isBackup: false, isCurrent: true,
                savedAt: Date(), liveVersion: "Ableton Live 12.4.17", tempo: 139.5, trackCount: 9,
                sceneCount: 8, pluginNames: ["EchoBoy", "FASTERMASTER", "Phase Plant", "Pro-Q 3"]),
            SetVersion(
                id: 4, fileName: "post_ben_ufo [2026-12-19 193753].als", isBackup: true,
                isCurrent: false, savedAt: Date(timeIntervalSinceNow: -86_400),
                liveVersion: "Ableton Live 12.4.17", tempo: 139.5, trackCount: 9, sceneCount: 8,
                pluginNames: ["EchoBoy", "Phase Plant", "Pro-Q 3"]),
            SetVersion(
                id: 3, fileName: "post_ben_ufo [2026-12-18 130836].als", isBackup: true,
                isCurrent: false, savedAt: Date(timeIntervalSinceNow: -400_000),
                liveVersion: "Ableton Live 12.4.6", tempo: 139.5, trackCount: 22, sceneCount: 8,
                pluginNames: ["Phase Plant", "Serum 2"]),
        ]
        var detail = ProjectDetail()
        detail.isLoaded = true
        detail.skipsLiveBackupFolders = false
        detail.versions = versions.enumerated().map { index, version in
            var copy = version
            let older = index + 1 < versions.count ? versions[index + 1] : nil
            copy.summary = SetVersionSummary.summary(for: version, previous: older)
            return copy
        }
        return detail
    }
}

#Preview("Set versions") {
    ProjectVersionsPanel(detail: .fixtureVersionsPreview())
        .padding(20)
        .shelfTheme()
        .frame(width: 400)
}
