import ShelfCore
import SwiftUI

/// The stat cards under the title (DESIGN.md §3.2): BPM, key, time signature, length, tracks,
/// created.
///
/// "Time in Live" is the mockup's seventh card. It needs Live's window title through the
/// Accessibility API and is still an open question (DESIGN.md §11), so the card is absent
/// rather than filled with a guess.
struct ProjectStatsGrid: View {
    let summary: LibraryStore.ProjectSummary
    let detail: ProjectDetail

    private var currentSet: SetFileRecord? { summary.currentSet }
    private var parsed: SetParsedDetails? { currentSet?.parsedDetails }

    var body: some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(minimum: 120), spacing: ShelfMetrics.Padding.inset),
                count: 6),
            alignment: .leading,
            spacing: ShelfMetrics.Padding.inset
        ) {
            bpm
            key
            timeSignature
            length
            tracks
            created
        }
    }

    private var bpm: some View {
        ShelfStatTile(
            label: "BPM",
            value: currentSet?.tempo.map(ShelfFormat.bpm) ?? ShelfGlyph.emDash,
            detail: currentSet?.tempo == nil ? nil : "from the set",
            valueSize: .stat,
            surface: .card)
    }

    /// Blank unless the set's Scale Mode says otherwise — Shelf never guesses a key
    /// (DESIGN.md §4.3).
    private var key: some View {
        let name = parsed?.keyName ?? ""
        return ShelfStatTile(
            label: "Key",
            value: name.isEmpty ? ShelfGlyph.emDash : name,
            detail: name.isEmpty ? "only read from Scale Mode" : "from Scale Mode",
            valueSize: .stat,
            surface: .card)
    }

    private var timeSignature: some View {
        ShelfStatTile(
            label: "Time sig.",
            value: currentSet?.timeSig ?? ShelfGlyph.emDash,
            valueSize: .stat,
            surface: .card)
    }

    /// A set with no arrangement has no length: it shows a session-idea scene count or nothing
    /// at all, never 0:00 (DESIGN.md §4.6).
    private var length: some View {
        let isSessionIdea = currentSet?.isSessionIdea ?? false
        let seconds = parsed?.arrangementLengthSeconds
        return ShelfStatTile(
            label: "Length",
            value: lengthValue(isSessionIdea: isSessionIdea, seconds: seconds),
            detail: lengthDetail(isSessionIdea: isSessionIdea, seconds: seconds),
            valueSize: isSessionIdea ? .small : .stat,
            surface: .card,
            isNumeric: !isSessionIdea)
    }

    private func lengthValue(isSessionIdea: Bool, seconds: Double?) -> String {
        if isSessionIdea { return "Session idea" }
        guard let seconds, seconds > 0 else { return ShelfGlyph.emDash }
        return ShelfFormat.duration(seconds)
    }

    private func lengthDetail(isSessionIdea: Bool, seconds: Double?) -> String? {
        if isSessionIdea {
            guard let scenes = currentSet?.sceneCount else { return nil }
            return scenes == 1 ? "1 scene" : "\(scenes) scenes"
        }
        guard let seconds, seconds > 0 else { return "no arrangement clips" }
        return "arrangement"
    }

    private var tracks: some View {
        ShelfStatTile(
            label: "Tracks",
            value: currentSet?.trackCount.map(ShelfFormat.count) ?? ShelfGlyph.emDash,
            detail: trackSplit,
            valueSize: .stat,
            surface: .card)
    }

    private var trackSplit: String? {
        guard let parsed else { return nil }
        let parts = [
            "\(parsed.audioTrackCount) audio",
            "\(parsed.midiTrackCount) MIDI",
        ]
        return ShelfFormat.joined(parts)
    }

    private var created: some View {
        let date = summary.project.createdAt
        return ShelfStatTile(
            label: "Created",
            value: date.map { ProjectDateText.day($0) } ?? ShelfGlyph.emDash,
            detail: date.map { ProjectDateText.relative($0) },
            valueSize: .stat,
            surface: .card)
    }
}
