import SwiftUI

/// dBFS → bar fill. Linear in decibels down to a −60 dBFS floor, which is where a master bus
/// stops being worth drawing.
enum MeterScale {
    static let floorDBFS: Double = -60

    static func fraction(dBFS: Double) -> Double {
        guard dBFS.isFinite else { return 0 }
        return min(1, max(0, (dBFS - floorDBFS) / -floorDBFS))
    }

    /// Green until the signal reaches full scale; the mockup only draws the green, but a meter
    /// that cannot show a clip is not a meter.
    static func color(dBFS: Double) -> Color {
        dBFS >= -0.1 ? ShelfColor.danger.foreground : ShelfColor.meterFill
    }

    static func text(dBFS: Double) -> String {
        dBFS.isFinite ? "\(ShelfFormat.decimal(dBFS, places: 0)) dB" : "silent"
    }
}

/// The live L/R peak meter (DESIGN.md §3.1, §7). 6×40 in the player bar, 8×110 on the project page.
struct LevelMeterBars: View {
    let levels: MeterSnapshot
    var barWidth: CGFloat = 6
    var height: CGFloat = 40
    var spacing: CGFloat = 3

    var body: some View {
        HStack(alignment: .bottom, spacing: spacing) {
            bar(dBFS: levels.leftPeakDBFS)
            bar(dBFS: levels.rightPeakDBFS)
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Level meter, left and right channels")
        .accessibilityValue(
            "left \(MeterScale.text(dBFS: levels.leftPeakDBFS)), "
                + "right \(MeterScale.text(dBFS: levels.rightPeakDBFS))")
    }

    private func bar(dBFS: Double) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(ShelfColor.meterTrack)
            .frame(width: barWidth, height: height)
            .overlay(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(MeterScale.color(dBFS: dBFS))
                    .frame(width: barWidth, height: height * MeterScale.fraction(dBFS: dBFS))
            }
    }
}

#Preview("Level meter") {
    HStack(alignment: .bottom, spacing: ShelfMetrics.Spacing.group) {
        VStack(spacing: ShelfMetrics.Spacing.m) {
            LevelMeterBars(levels: PlayerPreviewData.levels(left: -4, right: -5))
            Text("playing").shelfFont(.microLabel).foregroundStyle(ShelfColor.muted)
        }
        VStack(spacing: ShelfMetrics.Spacing.m) {
            LevelMeterBars(levels: .silent)
            Text("silent").shelfFont(.microLabel).foregroundStyle(ShelfColor.muted)
        }
        VStack(spacing: ShelfMetrics.Spacing.m) {
            LevelMeterBars(
                levels: PlayerPreviewData.levels(left: 0, right: -0.4),
                barWidth: 8,
                height: 110,
                spacing: 4)
            Text("clipping").shelfFont(.microLabel).foregroundStyle(ShelfColor.muted)
        }
    }
    .padding(ShelfMetrics.Padding.screen)
    .shelfTheme()
    .frame(width: 320, height: 200)
}
