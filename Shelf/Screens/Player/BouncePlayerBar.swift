import SwiftUI

/// The player bar along the bottom of the window (DESIGN.md §3.1): play/pause, title and time,
/// waveform, live L/R meter, and the integrated LUFS, true peak and stereo correlation of the
/// loaded bounce.
///
/// Pure and previewable — it owns no audio. `BouncePlayerBar` below is the wired version.
struct PlayerBarView: View {
    /// `Night Bus Home – mix v4`. Nil when nothing is loaded, which draws the idle bar.
    let title: String?
    let transport: PlayerTransport
    let analysis: BounceAnalysisState
    var onPlayPause: () -> Void = {}
    var onScrub: (WaveformScrubPhase, Double) -> Void = { _, _ in }
    /// The stretch being looped, if any (GitHub #9). Shown but not selectable here: looping is a
    /// window-wide mode, so the window-wide bar has to show what it is looping — but a 44pt strip
    /// is no place to drag a region out precisely, so selecting it belongs to the project page.
    var loop: WaveformLoop?

    var body: some View {
        HStack(spacing: ShelfMetrics.Spacing.xl) {
            transportButton
            titleBlock
            if !isIdle {
                waveformSlot
                trailing
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, ShelfMetrics.Padding.screen)
        .padding(.vertical, ShelfMetrics.Spacing.l)
        .frame(height: ShelfMetrics.Height.playerBar)
        .background(ShelfColor.surface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(ShelfColor.border)
                .frame(height: ShelfMetrics.Spacing.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Player")
    }

    private var isIdle: Bool { title == nil || title?.isEmpty == true }

    private var transportButton: some View {
        PlayButton(
            isPlaying: transport.isPlaying,
            isProminent: !isIdle,
            diameter: 40,
            accessibilityTitle: "Play",
            action: onPlayPause
        )
        .disabled(isIdle)
        .help(isIdle ? "Nothing is loaded" : (transport.isPlaying ? "Pause" : "Play"))
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
            Text(title ?? "Nothing playing")
                .shelfFont(.bodyEmphasis)
                .foregroundStyle(isIdle ? ShelfColor.muted : ShelfColor.text)
                .lineLimit(1)
                .truncationMode(.middle)
            if isIdle {
                Text("Pick a bounce to play it here.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .lineLimit(1)
            } else {
                Text(transport.elapsedText)
                    .shelfNumeric(.small)
                    .foregroundStyle(ShelfColor.muted)
            }
        }
        .frame(minWidth: 170, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var waveformSlot: some View {
        switch analysis {
        case .idle:
            Color.clear.frame(maxWidth: .infinity)
        case .analysing:
            analysingSlot
        case let .failed(message):
            failureSlot(message)
        case let .ready(analyzed):
            WaveformView(
                envelope: analyzed.envelope,
                progress: transport.progress,
                duration: transport.duration,
                style: .compact,
                isPlaying: transport.isPlaying,
                onScrub: onScrub,
                loop: loop)
        }
    }

    private var analysingSlot: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            ProgressView().controlSize(.small)
            Text("Measuring\(ShelfGlyph.ellipsis)")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Measuring this bounce")
    }

    private func failureSlot(_ message: String) -> some View {
        Text(message)
            .shelfFont(.small)
            .foregroundStyle(ShelfColor.danger.foreground)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var trailing: some View {
        HStack(alignment: .center, spacing: ShelfMetrics.Spacing.xl) {
            LevelMeterBars(levels: transport.levels)
            readouts
        }
    }

    private var readouts: some View {
        let loudness = analysis.analyzed?.loudness
        return HStack(alignment: .top, spacing: ShelfMetrics.Spacing.xl) {
            ShelfReadout(
                label: "Integrated",
                value: PlayerReadoutFormat.lufs(loudness?.integratedLUFS))
            ShelfReadout(
                label: "True peak",
                value: PlayerReadoutFormat.truePeak(loudness?.truePeakDBTP))
            ShelfReadout(
                label: "Stereo corr.",
                value: PlayerReadoutFormat.correlation(loudness?.correlation))
        }
        .fixedSize()
    }
}

/// The player bar wired to the real engine. `RootView` hangs it off the window's content with
/// `.safeAreaInset(edge: .bottom)`, so one bar serves every screen: playback outlives the screen
/// it was started from, and the transport has to outlive it too.
///
/// It reads `BouncePlayer` inside its own `body`, so the 30 Hz position updates redraw the bar and
/// nothing above it.
struct BouncePlayerBar: View {
    let player: BouncePlayer
    let store: BounceAnalysisStore
    /// Overrides the file name, for `Night Bus Home – mix v4`.
    var title: String?

    var body: some View {
        let url = player.currentBounce
        PlayerBarView(
            title: title ?? url.map(BounceNaming.title(for:)),
            transport: PlayerTransport(player: player),
            analysis: store.state(for: url),
            onPlayPause: { player.togglePlayPause() },
            onScrub: { phase, fraction in player.applyScrub(phase, fraction: fraction) },
            // Against the loaded bounce's own length, which is the one this bar draws.
            loop: player.loopRegion
                .flatMap { $0.fractions(ofDuration: player.duration) }
                .map { WaveformLoop(fractions: $0, isActive: player.isLooping) }
        )
        .task(id: url) {
            if let url { store.analyse(url) }
        }
    }
}

#Preview("Player bar") {
    let analyzed = PlayerPreviewData.analyzed()
    VStack(spacing: 0) {
        Spacer()
        PlayerBarView(
            title: "Night Bus Home \(ShelfGlyph.enDash) mix v4",
            transport: PlayerTransport(
                isPlaying: true,
                position: 134,
                duration: analyzed.duration,
                levels: PlayerPreviewData.levels(left: -4, right: -5)),
            analysis: .ready(analyzed))
        PlayerBarView(
            title: "Night Bus Home \(ShelfGlyph.enDash) mix v3",
            transport: PlayerTransport(duration: 341),
            analysis: .analysing)
        PlayerBarView(title: nil, transport: PlayerTransport(), analysis: .idle)
        PlayerBarView(
            title: "rough v1.wav",
            transport: PlayerTransport(),
            analysis: .failed("Couldn\(ShelfGlyph.apostrophe)t read rough v1.wav: the file is damaged."))
    }
    .shelfTheme()
    .frame(width: 1_080, height: 360)
}
