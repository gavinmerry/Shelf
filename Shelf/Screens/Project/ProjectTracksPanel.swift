import ShelfCore
import SwiftUI

/// "Tracks in vN" (DESIGN.md §3.2): colour, name, type, devices and clip count for every
/// track in the current set, read from the `.als` itself — no table stores them.
struct ProjectTracksPanel: View {
    @Environment(AppModel.self) private var model

    let summary: LibraryStore.ProjectSummary
    let detail: ProjectDetail

    /// Normalised names of plugins this set uses that are not installed on this Mac. Empty
    /// while `pluginAvailability` is nil, which means "not known yet", not "nothing missing".
    private var missingPluginKeys: Set<String> {
        guard let availability = model.pluginAvailability, availability.hasInstalledPlugins else {
            return []
        }
        let missing = detail.pluginUses.filter { !availability.isInstalled($0) }
        return Set(missing.map { PluginAvailability.normalise($0.name) })
    }

    var body: some View {
        ShelfPanel("Tracks in v\(max(summary.setCount, 1))", accessory: { subtitle }) {
            if !detail.isLoaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else if let failure = detail.parseFailure {
                message("Shelf could not read this set: \(failure)")
            } else if detail.tracks.isEmpty {
                message("This set has no tracks.")
            } else {
                table
            }
        }
    }

    private var subtitle: some View {
        Text(subtitleText)
            .shelfFont(.small)
            .foregroundStyle(ShelfColor.muted)
            .lineLimit(1)
    }

    private var subtitleText: String {
        guard detail.isLoaded, !detail.tracks.isEmpty else { return "" }
        var parts = [detail.tracks.count == 1 ? "1 track" : "\(detail.tracks.count) tracks"]
        if detail.groupTrackCount > 0 {
            parts.append(detail.groupTrackCount == 1 ? "1 group" : "\(detail.groupTrackCount) groups")
        }
        if detail.returnTrackCount > 0 {
            parts.append(detail.returnTrackCount == 1 ? "1 return" : "\(detail.returnTrackCount) returns")
        }
        return ShelfFormat.joined(parts)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .shelfFont(.small)
            .foregroundStyle(ShelfColor.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow
            ForEach(detail.tracks) { track in
                ShelfDivider()
                ProjectTrackRowView(track: track, missingPluginKeys: missingPluginKeys)
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: ShelfMetrics.Spacing.l) {
            Color.clear.frame(width: ProjectTrackRowView.swatchWidth, height: 1)
            ShelfColumnHeader("Track")
                .frame(width: ProjectTrackRowView.nameWidth, alignment: .leading)
            ShelfColumnHeader("Type")
                .frame(width: ProjectTrackRowView.typeWidth, alignment: .leading)
            ShelfColumnHeader("Devices")
                .frame(maxWidth: .infinity, alignment: .leading)
            ShelfColumnHeader("Clips")
                .frame(width: ProjectTrackRowView.clipsWidth, alignment: .trailing)
        }
        .padding(.bottom, ShelfMetrics.Spacing.m)
    }
}

/// One track row. Grouped children are indented; the fixture has no group tracks, so that
/// path is written defensively and has no test coverage yet (DESIGN.md §11).
private struct ProjectTrackRowView: View {
    static let swatchWidth: CGFloat = 10
    static let nameWidth: CGFloat = 150
    static let typeWidth: CGFloat = 64
    static let clipsWidth: CGFloat = 54

    let track: ProjectTrackRow
    let missingPluginKeys: Set<String>

    /// The mockup colours the whole device string red when any device in it is missing, not
    /// just the offending token.
    private var hasMissingPlugin: Bool {
        track.pluginNames.contains { missingPluginKeys.contains(PluginAvailability.normalise($0)) }
    }

    var body: some View {
        HStack(spacing: ShelfMetrics.Spacing.l) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(swatchColor)
                .frame(width: Self.swatchWidth, height: 24)
                .accessibilityHidden(true)

            Text(track.name)
                .shelfFont(.bodyEmphasis)
                .foregroundStyle(ShelfColor.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: Self.nameWidth, alignment: .leading)

            Text(typeLabel)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .frame(width: Self.typeWidth, alignment: .leading)

            Text(deviceText)
                .shelfFont(.small)
                .foregroundStyle(hasMissingPlugin ? ShelfColor.danger.foreground : ShelfColor.text2)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(deviceText)

            Text(clipText)
                .shelfNumeric(.small)
                .foregroundStyle(track.clipCount > 0 ? ShelfColor.text : ShelfColor.muted)
                .frame(width: Self.clipsWidth, alignment: .trailing)
        }
        .padding(.vertical, 9)
        .padding(.leading, track.isGrouped ? ShelfMetrics.Spacing.xl : 0)
        .accessibilityElement(children: .combine)
    }

    /// Live's own 70-colour track palette is not decoded yet (DESIGN.md §11 lists the track
    /// colour as an open question), so the swatch states the track type instead of inventing
    /// a colour and presenting it as Live's.
    private var swatchColor: Color {
        switch track.kind {
        case .audio: ShelfColor.info.foreground
        case .midi: ShelfColor.accent
        case .group: ShelfColor.statusFinished.foreground
        case .returnTrack: ShelfColor.neutral.foreground
        case .other: ShelfColor.disabled
        }
    }

    private var typeLabel: String {
        switch track.kind {
        case .audio: "Audio"
        case .midi: "MIDI"
        case .group: "Group"
        case .returnTrack: "Return"
        case .other: "Other"
        }
    }

    private var deviceText: String {
        guard !track.deviceNames.isEmpty else { return ShelfGlyph.emDash }
        return track.deviceNames
            .map { name in
                missingPluginKeys.contains(PluginAvailability.normalise(name))
                    ? "\(name) (not installed)"
                    : name
            }
            .joined(separator: ", ")
    }

    private var clipText: String {
        track.clipCount > 0 ? ShelfFormat.count(track.clipCount) : ShelfGlyph.emDash
    }
}

#Preview("Track rows") {
    VStack(alignment: .leading, spacing: 0) {
        ProjectTrackRowView(
            track: ProjectTrackRow(
                id: 0, name: "DRUMS", kind: .audio, isGrouped: false, clipCount: 18,
                deviceNames: ["Drum Rack", "Pro-Q 3"], pluginNames: ["Pro-Q 3"]),
            missingPluginKeys: [])
        ShelfDivider()
        ProjectTrackRowView(
            track: ProjectTrackRow(
                id: 1, name: "7-Phase Plant", kind: .midi, isGrouped: true, clipCount: 0,
                deviceNames: ["Phase Plant", "RC-20"], pluginNames: ["Phase Plant", "RC-20"]),
            missingPluginKeys: [PluginAvailability.normalise("RC-20")])
        ShelfDivider()
        ProjectTrackRowView(
            track: ProjectTrackRow(
                id: 2, name: "A-Reverb", kind: .returnTrack, isGrouped: false, clipCount: 0,
                deviceNames: ["EchoBoy"], pluginNames: ["EchoBoy"]),
            missingPluginKeys: [])
    }
    .padding(20)
    .shelfTheme()
    .frame(width: 640)
}
