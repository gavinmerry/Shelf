import ShelfCore
import SwiftUI

/// The project page's meter panel (DESIGN.md §3.2): L/R bars beside integrated and short-term
/// LUFS, true peak, loudness range and stereo correlation.
///
/// Integrated, true peak and loudness range are file measurements and never move. Short-term and
/// correlation follow the live meter while audio is playing and fall back to the file's measured
/// values when it stops — the panel says which through its tooltips.
struct BounceMeterPanel: View {
    let levels: MeterSnapshot
    let loudness: LoudnessResult?

    private let columns = [
        GridItem(.flexible(minimum: 96), spacing: ShelfMetrics.Spacing.l, alignment: .leading),
        GridItem(.flexible(minimum: 96), spacing: ShelfMetrics.Spacing.l, alignment: .leading),
    ]

    var body: some View {
        HStack(alignment: .center, spacing: ShelfMetrics.Spacing.xl) {
            LevelMeterBars(levels: levels, barWidth: 8, height: 110, spacing: 4)
            LazyVGrid(columns: columns, alignment: .leading, spacing: ShelfMetrics.Padding.inset) {
                integrated
                momentary
                shortTerm
                truePeak
                loudnessRange
                correlation
            }
        }
        .padding(ShelfMetrics.Spacing.l)
        .shelfSurface(.sunken)
    }

    private var integrated: some View {
        ShelfReadout(
            label: "Integrated",
            value: PlayerReadoutFormat.lufs(loudness?.integratedLUFS))
        .help("Integrated loudness of the whole file, gated to EBU R128.")
    }

    /// DESIGN.md §7 asks for momentary as well as short-term. The analyser has produced it since
    /// Phase 1 and nothing showed it: momentary is the 400 ms window, so it is the one that moves
    /// with the music rather than averaging it away.
    private var momentary: some View {
        ShelfReadout(
            label: "Momentary",
            value: PlayerReadoutFormat.lufs(
                levels.isLive ? levels.momentaryLUFS : loudness?.momentaryMaxLUFS))
        .help(levels.isLive
            ? "Momentary loudness over the last 400 milliseconds."
            : "The file\(ShelfGlyph.apostrophe)s highest momentary loudness.")
    }

    private var shortTerm: some View {
        ShelfReadout(
            label: "Short-term",
            value: PlayerReadoutFormat.lufs(
                levels.isLive ? levels.shortTermLUFS : loudness?.shortTermMaxLUFS))
        .help(levels.isLive
            ? "Short-term loudness over the last three seconds."
            : "The file\(ShelfGlyph.apostrophe)s highest short-term loudness.")
    }

    private var truePeak: some View {
        ShelfReadout(
            label: "True peak",
            value: PlayerReadoutFormat.truePeak(loudness?.truePeakDBTP))
        .help("Highest inter-sample peak, measured at 4\(ShelfGlyph.times) oversampling.")
    }

    private var loudnessRange: some View {
        ShelfReadout(
            label: "Loudness range",
            value: PlayerReadoutFormat.loudnessRange(loudness?.loudnessRange))
        .help("How much the loudness moves across the bounce.")
    }

    private var correlation: some View {
        ShelfReadout(
            label: "Stereo corr.",
            value: PlayerReadoutFormat.correlation(
                levels.isLive ? levels.correlation : loudness?.correlation))
        .help("+1 is mono, 0 is wide, below 0 means the channels fight each other.")
    }
}

#Preview("Meter panel") {
    HStack(alignment: .top, spacing: ShelfMetrics.Spacing.group) {
        BounceMeterPanel(
            levels: PlayerPreviewData.levels(left: -4, right: -5),
            loudness: PlayerPreviewData.loudness())
        .frame(width: 300)

        BounceMeterPanel(levels: .silent, loudness: nil)
            .frame(width: 300)
    }
    .padding(ShelfMetrics.Padding.screen)
    .shelfTheme()
    .frame(width: 680, height: 200)
}
