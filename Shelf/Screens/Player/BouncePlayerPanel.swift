import ShelfCore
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
/// waveform with its time ruler and seek controls, and the meter panel.
///
/// Drop-in: hand it the project's bounces and a shared `BouncePlayer` and `BounceAnalysisStore`.
/// It starts the background analysis for whichever bounce is selected and loads the player on
/// first play, so the window's bar and this panel stay in step.
///
/// A/B comparison with loudness matching is Phase 3. The trailing end of the header row and the
/// sixth cell of the meter grid are where it goes, so neither is used here.
///
/// **Note pins** (DESIGN.md §7) are wired in when `notePins` is supplied and the selected bounce is
/// a row the indexer has seen — a pin belongs to `note_pin.bounce_id`, so a file with no row has
/// nowhere to put one.
struct BouncePlayerPanel: View {
    /// How far the skip buttons move. Ten seconds is the common step and what #9 asks for; the
    /// key bindings that will share it are a separate change (#8).
    static let skipSeconds: TimeInterval = 10

    let items: [BouncePanelItem]
    @Binding var selection: URL?
    let player: BouncePlayer
    let store: BounceAnalysisStore
    /// Omitted by the previews and by anything with no database behind it, which turns pins off
    /// rather than showing an empty list that cannot be added to.
    var notePins: NotePinStore?

    /// Optional for the same reason `notePins` is: the previews have no window behind them. When
    /// it is absent the output menu falls back to setting the player directly.
    @Environment(SettingsModel.self) private var settings: SettingsModel?

    @State private var pins: [NotePinRecord] = []
    /// The timestamp a composer is open for. Non-nil means the sheet is up.
    @State private var composingAt: Double?
    @State private var pinFailure: String?

    var body: some View {
        ShelfCard(.panel, spacing: ShelfMetrics.Spacing.xl) {
            header
            content
        }
        .task(id: selection) {
            if let selection { store.analyse(selection) }
        }
        .task(id: selectedBounceID) {
            await loadPins()
        }
        .onAppear {
            if selection == nil { selection = items.first?.url }
        }
        .onChange(of: items) { _, newItems in
            if let selection, newItems.contains(where: { $0.url == selection }) { return }
            selection = newItems.first?.url
        }
        .sheet(isPresented: composerBinding) {
            NotePinComposer(
                seconds: composingAt ?? 0,
                onSave: { text in
                    let seconds = composingAt ?? 0
                    composingAt = nil
                    Task { await addPin(at: seconds, text: text) }
                },
                onCancel: { composingAt = nil })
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
                    // The mockup's meter panel is `flex: 0 1 300px` — 300 at rest, but allowed
                    // to give space back. Pinned at exactly 300 it never did, so a narrow window
                    // took it all out of the waveform. 262 is the panel's own floor: two 96pt
                    // readout columns, the L/R bars and its padding, below which it would clip.
                    .frame(minWidth: 262, maxWidth: 300)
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
                    isPlaying: transport.isPlaying,
                    onScrub: scrub,
                    onOptionClick: canPin ? { fraction in
                        beginComposing(at: fraction * transport.duration)
                    } : nil,
                    loop: waveformLoop,
                    onSelectLoop: selectLoop)
                    // The markers sit over the waveform rather than being drawn by it: a Canvas
                    // stroke cannot be hovered, clicked or reached by keyboard, and these are
                    // controls.
                    .overlay(alignment: .topLeading) {
                        NotePinsOverlay(
                            pins: pins,
                            duration: transport.duration,
                            onSelect: { pin in seek(to: pin.seconds) })
                    }
            }
            WaveformRuler(duration: transport.duration)
            seekControls
            if canPin || !pins.isEmpty { notePinSection }
            fileRow
        }
        // A floor so the waveform cannot be squeezed to nothing once the meters stop shrinking.
        .frame(minWidth: 240, maxWidth: .infinity)
    }

    /// Under the ruler rather than beside the 52pt button: it keeps the three-column shape the
    /// mockup draws, and leaves the trailing end of the header free for the Phase 3 A/B column.
    private var seekControls: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            TransportButton(symbol: "backward.end.fill", title: "Jump to start", action: jumpToStart)
            TransportButton(
                symbol: "gobackward.10",
                title: "Back \(Int(Self.skipSeconds)) seconds") { skip(by: -Self.skipSeconds) }
            TransportButton(
                symbol: "goforward.10",
                title: "Forward \(Int(Self.skipSeconds)) seconds") { skip(by: Self.skipSeconds) }
            TransportButton(
                symbol: player.loopRegion == nil ? "repeat" : "repeat.1",
                title: loopTitle,
                isOn: player.isLooping
            ) {
                player.isLooping.toggle()
            }
            .help(loopHelp)
            if player.loopRegion != nil {
                // Only while there is one to clear. Shift-dragging a new region replaces the old,
                // so this is the only way back to looping the whole bounce without switching the
                // mode off, and a shift-click too short to be a region deliberately leaves the
                // existing one alone rather than clearing it by accident.
                TransportButton(symbol: "xmark", title: "Clear loop region") {
                    player.clearLoopRegion()
                }
            }
            if canPin {
                // The discoverable half of the gesture (DESIGN.md §7): a visible button, reachable
                // by keyboard, that pins at the playhead. Option-clicking the waveform pins
                // anywhere; a plain click still scrubs.
                TransportButton(symbol: "text.bubble", title: "Add note") {
                    beginComposing(at: transport.position)
                }
            }
            Spacer(minLength: ShelfMetrics.Spacing.l)
            timeReadout
        }
        .disabled(selection == nil)
    }

    /// What the bounce is as a file, and a way to it (GitHub #9).
    ///
    /// The panel used to say nothing about the file beyond a tooltip on its tab, so the one screen
    /// where a mix gets judged could not answer "is this the 48k master or the 44.1k rough".
    @ViewBuilder
    private var fileRow: some View {
        if let facts = fileFacts {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                Text(facts.summary)
                    .shelfNumeric(.micro)
                    .foregroundStyle(ShelfColor.muted)
                    .lineLimit(1)
                    .help(selection?.path ?? "")
                Spacer(minLength: ShelfMetrics.Spacing.m)
                outputDeviceMenu
                Button("Show in Finder") {
                    if let selection { FolderPicker.revealInFinder(selection.path) }
                }
                .buttonStyle(.shelfActionSecondary)
                .disabled(selection == nil)
            }
            .padding(.top, ShelfMetrics.Spacing.s)
        }
    }

    /// Whichever facts are known. The size is read from disk; the rate and channel count come from
    /// the analysis, so they are absent until it finishes and the row shows what it has rather than
    /// waiting for all of it.
    private var fileFacts: BounceFileFacts? {
        guard let selection else { return nil }
        let properties = store.analyzed(selection)?.analysis.properties
        return BounceFileFacts.forFile(
            at: selection,
            sampleRate: properties?.sampleRate,
            channelCount: properties?.channelCount)
    }

    /// The same choice as Settings ▸ Bounces & audio, where it is easy to miss and a long way from
    /// the thing being listened to. Switching monitors mid-comparison is exactly the sort of thing
    /// that happens here, so it belongs on this screen too (GitHub #9).
    private var outputDeviceMenu: some View {
        Menu {
            Picker("Output device", selection: outputBinding) {
                Text(systemDefaultLabel).tag(AudioOutputSelection.systemDefault)
                ForEach(player.outputDevices) { device in
                    Text(device.name).tag(AudioOutputSelection.device(uid: device.id))
                }
                if let missing = player.outputSelection.uid,
                   !player.outputDevices.contains(where: { $0.id == missing }) {
                    // A chosen device that is not connected still has to show, or the menu would
                    // look as though "same as system" were selected and quietly become true on the
                    // next edit.
                    Text("Chosen device, not connected").tag(AudioOutputSelection.device(uid: missing))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(outputDeviceLabel, systemImage: "hifispeaker")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Which device Shelf plays bounces through. It never touches Live\(ShelfGlyph.apostrophe)s audio settings.")
    }

    private var systemDefaultLabel: String {
        guard let name = AudioOutputDevices.systemDefault()?.name else { return "Same as system" }
        return "Same as system (\(name))"
    }

    private var outputDeviceLabel: String {
        player.effectiveOutputDevice?.name ?? "Output"
    }

    /// Writes the preference, not the player: the window applies the preference to the player, so
    /// going through the store is what keeps this menu and Settings showing the same thing — and
    /// what makes the choice survive a relaunch.
    private var outputBinding: Binding<AudioOutputSelection> {
        Binding(
            get: { settings?.outputSelection ?? player.outputSelection },
            set: { selection in
                if let settings {
                    settings.setOutputDeviceUID(selection.uid)
                } else {
                    // No preferences behind this panel — the previews. Still worth honouring, so
                    // the control is not dead in them.
                    player.outputSelection = selection
                }
            })
    }

    /// The list under the ruler, and whatever went wrong last time.
    @ViewBuilder
    private var notePinSection: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            NotePinList(
                pins: pins,
                onPlay: { pin in seek(to: pin.seconds) },
                onDelete: { pin in Task { await removePin(pin) } })
            if let pinFailure {
                Text(pinFailure)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.danger.foreground)
            }
        }
        .padding(.top, ShelfMetrics.Spacing.s)
    }

    /// `2:14 / 6:12` and `−3:58`. The bar has the elapsed figure but the project page had no
    /// "where am I" number at all — only the ruler, which does not move.
    ///
    /// Both stay separate accessibility elements reading their own numbers: combining them would
    /// make one stop that says "2:14 / 6:12 −3:58", which is worse spoken than it looks written.
    private var timeReadout: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            Text(transport.elapsedText)
                .shelfNumeric(.small)
                .foregroundStyle(ShelfColor.text2)
            Text(transport.remainingText)
                .shelfNumeric(.small)
                .foregroundStyle(ShelfColor.muted)
                .accessibilityLabel("\(transport.remainingText) left")
        }
        .help("Elapsed of total, and the time left")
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

    // MARK: - Looping

    /// Drawn against the bounce on screen, which is not always the one loaded: the region is held
    /// in seconds, so over a different bounce it covers a different fraction — and over one that
    /// ends before it starts, none at all.
    private var waveformLoop: WaveformLoop? {
        guard let region = player.loopRegion,
              let fractions = region.fractions(ofDuration: transport.duration)
        else { return nil }
        return WaveformLoop(fractions: fractions, isActive: player.isLooping)
    }

    private var loopTitle: String {
        player.loopRegion == nil ? "Loop" : "Loop the selection"
    }

    private var loopHelp: String {
        player.loopRegion == nil
            ? "Play this bounce on repeat. Shift-drag the waveform to loop one stretch of it."
            : "Loop the selected stretch. Shift-drag to select another, or clear it to loop the whole bounce."
    }

    /// The selected bounce has to be the loaded one before a region in seconds means anything:
    /// the fractions are of *this* waveform, and the duration they are multiplied by must be the
    /// same file's.
    private func selectLoop(_ from: Double, _ to: Double) {
        guard let selection else { return }
        if player.currentBounce != selection {
            player.load(selection, analysis: store.analyzed(selection)?.analysis)
        }
        let duration = player.duration
        guard duration > 0 else { return }
        player.setLoopRegion(from: from * duration, to: to * duration)
    }

    // MARK: - Note pins

    /// The `bounce` row the selection is, if the indexer has seen it.
    private var selectedBounceID: Int64? {
        guard let selection else { return nil }
        return items.first { $0.url == selection }?.bounceID
    }

    /// Pins need somewhere to live and something to belong to.
    private var canPin: Bool { notePins != nil && selectedBounceID != nil }

    private var composerBinding: Binding<Bool> {
        Binding(get: { composingAt != nil }, set: { if !$0 { composingAt = nil } })
    }

    /// Clamped into the file: option-clicking the very edge, or hitting Add note before anything
    /// has loaded, must not write a pin outside the bounce it belongs to.
    private func beginComposing(at seconds: Double) {
        guard canPin else { return }
        let duration = transport.duration
        composingAt = duration > 0 ? min(max(0, seconds), duration) : 0
    }

    private func loadPins() async {
        guard let notePins, let bounceID = selectedBounceID else {
            pins = []
            return
        }
        do {
            pins = try await notePins.pins(bounceID: bounceID)
            pinFailure = nil
        } catch {
            pins = []
            pinFailure = "Those notes could not be read: \(error.localizedDescription)"
        }
    }

    private func addPin(at seconds: Double, text: String) async {
        guard let notePins, let bounceID = selectedBounceID else { return }
        do {
            // The duration goes in so the store clamps too: this view's own clamp is about the
            // pointer landing outside the waveform, and the store's is about the record never
            // claiming a moment the file does not have.
            _ = try await notePins.addPin(
                bounceID: bounceID,
                seconds: seconds,
                text: text,
                duration: transport.duration > 0 ? transport.duration : nil)
            pinFailure = nil
        } catch {
            pinFailure = "That note could not be saved: \(error.localizedDescription)"
        }
        // Re-read rather than appending: the store sorts by time, and a pin added before an
        // existing one has to renumber the markers.
        await loadPins()
    }

    private func removePin(_ pin: NotePinRecord) async {
        guard let notePins, let id = pin.id else { return }
        do {
            try await notePins.removePin(id: id)
            pinFailure = nil
        } catch {
            pinFailure = "That note could not be deleted: \(error.localizedDescription)"
        }
        await loadPins()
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

    private func jumpToStart() {
        seek(to: 0)
    }

    private func skip(by delta: TimeInterval) {
        seek(to: transport.position + delta)
    }

    /// Moves the playhead inside the selected bounce, loading it first when the engine is on a
    /// different one — the same thing scrubbing the waveform does, so the two agree.
    private func seek(to seconds: TimeInterval) {
        guard let selection else { return }
        if player.currentBounce != selection {
            // Nothing of this bounce is loaded, so the playhead is already at its start: only a
            // move forward has anywhere to go, and that needs the file open to know its length.
            guard seconds > 0 else { return }
            player.load(selection, analysis: store.analyzed(selection)?.analysis)
        }
        player.seek(to: seconds)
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
