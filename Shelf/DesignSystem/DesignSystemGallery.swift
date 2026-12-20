import SwiftUI

/// Every shared component on one surface, so the set can be eyeballed against
/// `design/screens/*.png` without running the app.
struct DesignSystemGallery: View {
    @State private var rating = 4
    @State private var search = ""
    @State private var notes = "Kick too boomy at 1:40 drop. Try sidechain on the pad."
    @State private var activeFilter = "All"

    private let filters = ["All", "Instruments", "Effects", "Missing", "Never used"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
                header
                banner
                HStack(alignment: .top, spacing: ShelfMetrics.Spacing.group) {
                    VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
                        statusesAndBadges
                        chips
                        statCards
                    }
                    VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
                        detailPanel
                        emptyState
                    }
                    .frame(width: 320)
                }
            }
            .padding(ShelfMetrics.Padding.screen)
        }
        .shelfTheme()
    }

    private var header: some View {
        HStack(spacing: ShelfMetrics.Spacing.l) {
            Text("Shelf").shelfFont(.wordmark)
            ShelfSearchField(
                text: $search,
                prompt: "Search projects, plugins, samples, notes\(ShelfGlyph.ellipsis)",
                label: "Search projects"
            )
            .frame(maxWidth: 360)
            Button("Rescan") {}.buttonStyle(.shelfSecondary)
            Button("Back up 4 changed") {}.buttonStyle(.shelfPrimary)
        }
    }

    private var banner: some View {
        ShelfBanner(
            .danger,
            title: "3 samples are missing in \u{201C}untitled jam 14 Oct\u{201D}",
            message: "vox chop 2.wav and 2 others can\u{2019}t be found. Live will open the set with those clips silent.",
            onDismiss: {}
        ) {
            Button("Open in Live") {}.buttonStyle(.shelfDanger)
            Button("See which clips") {}.buttonStyle(.shelfDangerGhost)
        }
    }

    private var statusesAndBadges: some View {
        ShelfPanel("Statuses and health") {
            HStack(spacing: 8) {
                ForEach(ShelfStatus.allCases) { StatusPill($0) }
            }
            ShelfDivider()
            HStack(spacing: 8) {
                HealthBadge(.missingSamples(3))
                HealthBadge(.missingPlugins(2))
                HealthBadge(.changedSinceBackup)
            }
            HStack(spacing: 8) {
                HealthBadge(.readyToArchive)
                HealthBadge(.verified("19 Nov"))
                HealthBadge(.installed)
            }
            HStack(spacing: 14) {
                HealthBadge(.allSamplesFound(nil), style: .plain, showsSymbol: false)
                HealthBadge(.neverBackedUp, style: .plain, showsSymbol: false)
                HealthBadge(.inArchiveZip, style: .plain, showsSymbol: false)
            }
        }
    }

    private var chips: some View {
        ShelfPanel("Chips and rating") {
            HStack(spacing: 8) {
                ForEach(filters, id: \.self) { filter in
                    FilterChip(filter, isOn: filter == activeFilter) { activeFilter = filter }
                }
            }
            HStack(spacing: 6) {
                TagChip("techno")
                TagChip("ep-2027")
                AddTagChip {}
                Spacer()
                StarRating(rating: $rating)
            }
            HStack(spacing: 6) {
                PluginChip("Serum", instanceCount: 3)
                PluginChip("Pro-Q 3", instanceCount: 11)
                PluginChip("RC-20", isMissing: true)
                PluginChip.overflow("+4 Live devices")
            }
        }
    }

    private var statCards: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ShelfStatTile(label: "BPM", value: "124", detail: "from the set", valueSize: .stat, surface: .card)
                ShelfStatTile(label: "Key", value: "F\(ShelfGlyph.sharp) minor", detail: "from Scale Mode", valueSize: .stat, surface: .card)
                ShelfStatTile(label: "Length", value: ShelfFormat.duration(372), detail: "arrangement", valueSize: .stat, surface: .card)
            }
            HStack(spacing: 18) {
                ShelfReadout(label: "Integrated", value: ShelfFormat.lufs(-9.8))
                ShelfReadout(label: "True peak", value: ShelfFormat.truePeak(-0.6))
                ShelfReadout(label: "Stereo corr.", value: ShelfFormat.correlation(0.42))
                ShelfReadout(label: "vs v3", value: ShelfFormat.loudnessDelta(1.4), valueColor: ShelfColor.warning.foreground)
            }
        }
    }

    private var detailPanel: some View {
        ShelfCard(.panel) {
            HStack(spacing: 8) {
                StatusPill(.mixing)
                StarRating(rating: rating)
            }
            Text("Night Bus Home").shelfFont(.panelTitle)
            ShelfPathLabel("~/Music/Projects/Night Bus Home Project")
            HStack(spacing: 10) {
                ShelfStatTile(label: "BPM", value: "124")
                ShelfStatTile(label: "Tracks", value: "27")
            }
            ShelfSectionLabel("Bounces")
            ShelfStatRow(
                label: "Night Bus Home \(ShelfGlyph.enDash) mix v4.wav",
                value: ShelfFormat.lufs(-9.8),
                valueColor: ShelfColor.muted,
                valueSize: .small
            )
            ShelfSectionLabel("Notes")
            ShelfTextArea(text: $notes)
        }
    }

    private var emptyState: some View {
        ShelfCard(.panel) {
            EmptyStateView(
                symbol: "waveform.slash",
                title: "No bounce yet",
                message: "Export audio from Live and it will appear here.",
                actionTitle: "Show in Finder"
            ) {}
            .frame(height: 200)
        }
    }
}

#Preview("Design system") {
    DesignSystemGallery()
        .frame(width: 1080, height: 900)
}
