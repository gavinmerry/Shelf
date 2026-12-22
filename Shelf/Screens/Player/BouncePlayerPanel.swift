import SwiftUI

/// The bounce tabs, newest first (DESIGN.md §3.2).
struct BounceTabStrip: View {
    let items: [BouncePanelItem]
    @Binding var selection: URL?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                ForEach(items) { item in
                    FilterChip(item.label, isOn: item.url == selection) {
                        selection = item.url
                    }
                    .help(item.url.path)
                }
            }
            .padding(.vertical, ShelfMetrics.Spacing.hairline)
        }
        .scrollIndicators(.hidden)
        .accessibilityLabel("Bounces")
    }
}

/// The Bounces panel on the project page (DESIGN.md §3.2): tab strip, 52pt transport, the large
/// waveform with its time ruler, and the meter panel.
///
/// Drop-in: hand it the project's bounces and a shared `BouncePlayer` and `BounceAnalysisStore`.
/// It starts the background analysis for whichever bounce is selected and loads the player on
/// first play, so the Library bar and this panel stay in step.
///
/// A/B comparison with loudness matching, and note pins, are Phase 3 and are not drawn here.
struct BouncePlayerPanel: View {
    let items: [BouncePanelItem]
    @Binding var selection: URL?
    let player: BouncePlayer
    let store: BounceAnalysisStore

    var body: some View {
        ShelfCard(.panel, spacing: ShelfMetrics.Spacing.xl) {
            header
            content
        }
        .task(id: selection) {
            if let selection { store.analyse(selection) }
        }
        .onAppear {
            if selection == nil { selection = items.first?.url }
        }
        .onChange(of: items) { _, newItems in
            if let selection, newItems.contains(where: { $0.url == selection }) { return }
            selection = newItems.first?.url
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: ShelfMetrics.Padding.inset) {
            Text("Bounces")
                .shelfFont(.sectionHeading)
                .foregroundStyle(ShelfColor.text)
                .accessibilityAddTraits(.isHeader)
            BounceTabStrip(items: items, selection: $selection)
        }
    }

    @ViewBuilder
    private var content: some View {
        if items.isEmpty {
            EmptyStateView(
                symbol: "waveform.slash",
                title: "No bounces yet",
                message: "Export a mix from Live into the project folder and it shows up here, with its loudness measured.")
            .frame(height: 150)
        } else {
            HStack(alignment: .center, spacing: ShelfMetrics.Spacing.xl) {
                transportButton
                waveformColumn
                BounceMeterPanel(levels: transport.levels, loudness: analysis.analyzed?.loudness)
                    .frame(width: 300)
            }
        }
    }

    private var transportButton: some View {
        PlayButton(
            isPlaying: transport.isPlaying,
            isProminent: true,
            diameter: 52,
            accessibilityTitle: "Play",
            action: togglePlayPause
        )
        .disabled(selection == nil)
    }

    @ViewBuilder
    private var waveformColumn: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            switch analysis {
            case .idle, .analysing:
                analysingSurface
            case let .failed(message):
                failureSurface(message)
            case let .ready(analyzed):
                WaveformView(
                    envelope: analyzed.envelope,
                    progress: transport.progress,
                    duration: transport.duration,
                    style: .large,
                    onScrub: scrub)
            }
            WaveformRuler(duration: transport.duration)
        }
        .frame(maxWidth: .infinity)
    }

    private var analysingSurface: some View {
        VStack(spacing: ShelfMetrics.Spacing.m) {
            ProgressView().controlSize(.small)
            Text("Measuring loudness and waveform\(ShelfGlyph.ellipsis)")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        }
        .frame(maxWidth: .infinity)
        .frame(height: WaveformStyle.large.height)
        .shelfSurface(.sunken)
    }

    private func failureSurface(_ message: String) -> some View {
        VStack(spacing: ShelfMetrics.Spacing.m) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 18))
                .foregroundStyle(ShelfColor.danger.foreground)
            Text(message)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.danger.foreground)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .frame(height: WaveformStyle.large.height)
        .shelfSurface(.sunken)
    }

    // MARK: - Playback

    private var analysis: BounceAnalysisState {
        store.state(for: selection)
    }

    /// The engine only knows about the bounce it has loaded. When another one is selected, the
    /// panel shows a transport parked at zero with the analysed duration, not the other file's.
    private var transport: PlayerTransport {
        guard let selection, player.currentBounce == selection else {
            return PlayerTransport(duration: store.analyzed(selection)?.duration ?? 0)
        }
        return PlayerTransport(player: player)
    }

    private func togglePlayPause() {
        guard let selection else { return }
        if player.currentBounce == selection {
            player.togglePlayPause()
        } else {
            player.load(selection, analysis: store.analyzed(selection)?.analysis)
            player.play()
        }
    }

    private func scrub(_ phase: WaveformScrubPhase, fraction: Double) {
        guard let selection else { return }
        if player.currentBounce != selection {
            player.load(selection, analysis: store.analyzed(selection)?.analysis)
        }
        player.applyScrub(phase, fraction: fraction)
    }
}

#Preview("Bounces panel") {
    BouncePanelPreviewHarness()
        .shelfTheme()
        .frame(width: 1_040, height: 640)
}

private struct BouncePanelPreviewHarness: View {
    @State private var selection: URL? = PlayerPreviewData.bounceURL
    @State private var pendingSelection: URL? = PlayerPreviewData.pendingBounceURL
    @State private var emptySelection: URL?

    private let player = BouncePlayer()
    private let readyStore = PlayerPreviewData.store()
    private let analysingStore = BounceAnalysisStore(runsAnalysis: false)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
                BouncePlayerPanel(
                    items: PlayerPreviewData.items,
                    selection: $selection,
                    player: player,
                    store: readyStore)

                BouncePlayerPanel(
                    items: PlayerPreviewData.items,
                    selection: $pendingSelection,
                    player: player,
                    store: analysingStore)

                BouncePlayerPanel(
                    items: [],
                    selection: $emptySelection,
                    player: player,
                    store: analysingStore)
            }
            .padding(ShelfMetrics.Padding.screen)
        }
    }
}
