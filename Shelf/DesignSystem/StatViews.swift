import SwiftUI

/// Label above a monospaced value, with an optional sub-line. The detail-panel
/// tile (`.inset`, 16pt value), the project stat card (`.card`, 18pt) and the
/// Plugins summary card (`.card`, 20pt) are all this view.
struct ShelfStatTile: View {
    private let label: String
    private let value: String
    private let detail: String?
    private let valueSize: ShelfNumberSize
    private let valueColor: Color
    private let surface: ShelfSurface
    private let isNumeric: Bool

    init(
        label: String,
        value: String,
        detail: String? = nil,
        valueSize: ShelfNumberSize = .tile,
        valueColor: Color = ShelfColor.text,
        surface: ShelfSurface = .inset,
        isNumeric: Bool = true
    ) {
        self.label = label
        self.value = value
        self.detail = detail
        self.valueSize = valueSize
        self.valueColor = valueColor
        self.surface = surface
        self.isNumeric = isNumeric
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .shelfFont(.microLabel)
                .foregroundStyle(ShelfColor.muted)
            Group {
                if isNumeric {
                    Text(value).shelfNumeric(valueSize)
                } else {
                    Text(value).shelfFont(ShelfTextStyle(size: valueSize.pointSize, weight: .medium))
                }
            }
            .foregroundStyle(valueColor)
            .padding(.top, 4)
            if let detail {
                Text(detail)
                    .shelfFont(.microLabel)
                    .foregroundStyle(ShelfColor.muted)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(surface.padding)
        .shelfSurface(surface)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(detail.map { "\(value), \($0)" } ?? value)
    }
}

/// Label on the left, value on the right. The value is monospaced by default.
struct ShelfStatRow: View {
    private let label: String
    private let value: String
    private let detail: String?
    private let valueColor: Color
    private let valueSize: ShelfNumberSize
    private let isNumeric: Bool

    init(
        label: String,
        value: String,
        detail: String? = nil,
        valueColor: Color = ShelfColor.text,
        valueSize: ShelfNumberSize = .body,
        isNumeric: Bool = true
    ) {
        self.label = label
        self.value = value
        self.detail = detail
        self.valueColor = valueColor
        self.valueSize = valueSize
        self.isNumeric = isNumeric
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ShelfMetrics.Spacing.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .shelfFont(.bodyEmphasis)
                    .foregroundStyle(ShelfColor.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail {
                    Text(detail)
                        .shelfFont(.small)
                        .foregroundStyle(ShelfColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Group {
                if isNumeric {
                    Text(value).shelfNumeric(valueSize)
                } else {
                    Text(value).shelfFont(.small)
                }
            }
            .foregroundStyle(valueColor)
            .lineLimit(1)
            .layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Small label over a monospaced value, no background — the player and meter
/// readouts (`Integrated` / `−9.8 LUFS`).
struct ShelfReadout: View {
    private let label: String
    private let value: String
    private let valueColor: Color

    init(label: String, value: String, valueColor: Color = ShelfColor.text) {
        self.label = label
        self.value = value
        self.valueColor = valueColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .shelfFont(.microLabel)
                .foregroundStyle(ShelfColor.muted)
            ShelfNumber(value, color: valueColor)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(value)
    }
}

/// A file path: monospaced, middle-truncated, selectable.
struct ShelfPathLabel: View {
    private let path: String
    private let size: ShelfNumberSize

    init(_ path: String, size: ShelfNumberSize = .small) {
        self.path = path
        self.size = size
    }

    var body: some View {
        Text(path)
            .shelfNumeric(size)
            .foregroundStyle(ShelfColor.muted)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
            .help(path)
    }
}

#Preview("Stats") {
    VStack(alignment: .leading, spacing: 20) {
        ShelfSectionLabel("Tiles")
        HStack(spacing: 10) {
            ShelfStatTile(label: "BPM", value: "124")
            ShelfStatTile(label: "Key", value: "F\(ShelfGlyph.sharp)m")
            ShelfStatTile(label: "Length", value: ShelfFormat.duration(372))
            ShelfStatTile(label: "Tracks", value: "27")
        }
        ShelfSectionLabel("Cards")
        HStack(spacing: 10) {
            ShelfStatTile(label: "Installed", value: "64", detail: "VST3 41 \(ShelfGlyph.middot) AU 52", valueSize: .headline, surface: .card)
            ShelfStatTile(label: "Missing", value: "2", detail: "used but not installed", valueSize: .headline, valueColor: ShelfColor.danger.foreground, surface: .card)
            ShelfStatTile(label: "Time in Live", value: "\(ShelfGlyph.approximately) 18 h", detail: "across 11 sessions", valueSize: .stat, surface: .card)
        }
        ShelfSectionLabel("Rows")
        ShelfCard(.panel) {
            ShelfStatRow(label: "Night Bus Home \(ShelfGlyph.enDash) mix v4.wav", value: ShelfFormat.lufs(-9.8), valueColor: ShelfColor.muted)
            ShelfDivider()
            ShelfStatRow(label: "Night Bus Home v4.als", value: "Today 08:41", detail: "Current \(ShelfGlyph.middot) +2 tracks", valueColor: ShelfColor.muted, isNumeric: false)
        }
        ShelfSectionLabel("Readouts and paths")
        HStack(spacing: 18) {
            ShelfReadout(label: "Integrated", value: ShelfFormat.lufs(-9.8))
            ShelfReadout(label: "True peak", value: ShelfFormat.truePeak(-0.6))
            ShelfReadout(label: "vs v3", value: ShelfFormat.loudnessDelta(1.4), valueColor: ShelfColor.warning.foreground)
        }
        ShelfPathLabel("~/Music/Projects/Night Bus Home Project/Night Bus Home.als")
    }
    .padding(20)
    .shelfTheme()
    .frame(width: 620)
}
