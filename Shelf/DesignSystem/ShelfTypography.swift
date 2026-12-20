import SwiftUI

struct ShelfTextStyle: Sendable, Equatable {
    let size: CGFloat
    let weight: Font.Weight
    let design: Font.Design
    let tracking: CGFloat

    init(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default, tracking: CGFloat = 0) {
        self.size = size
        self.weight = weight
        self.design = design
        self.tracking = tracking
    }

    var font: Font { .system(size: size, weight: weight, design: design) }
}

extension ShelfTextStyle {
    static let pageTitle = ShelfTextStyle(size: 30, weight: .bold, tracking: -0.6)
    static let screenHeadline = ShelfTextStyle(size: 22, weight: .bold, tracking: -0.22)
    static let panelTitle = ShelfTextStyle(size: 20, weight: .semibold)
    static let screenTitle = ShelfTextStyle(size: 18, weight: .semibold)
    static let wordmark = ShelfTextStyle(size: 15, weight: .bold, tracking: -0.15)
    static let sectionHeading = ShelfTextStyle(size: 15, weight: .semibold)

    static let body = ShelfTextStyle(size: 13)
    static let bodyEmphasis = ShelfTextStyle(size: 13, weight: .medium)
    static let bodyStrong = ShelfTextStyle(size: 13, weight: .semibold)
    static let controlPrimary = ShelfTextStyle(size: 13, weight: .semibold)

    static let small = ShelfTextStyle(size: 12)
    static let smallEmphasis = ShelfTextStyle(size: 12, weight: .medium)
    static let smallStrong = ShelfTextStyle(size: 12, weight: .semibold)

    static let sectionLabel = ShelfTextStyle(size: 11, weight: .semibold, tracking: 0.88)
    static let columnHeader = ShelfTextStyle(size: 11, weight: .semibold, tracking: 0.66)
    static let microLabel = ShelfTextStyle(size: 11)

    static func mono(_ size: ShelfNumberSize, weight: Font.Weight = .regular) -> ShelfTextStyle {
        ShelfTextStyle(size: size.pointSize, weight: weight, design: .monospaced)
    }
}

/// Every number a user reads is monospaced (DESIGN.md §2). These are the sizes
/// the mockup actually uses; picking one of them is the whole decision.
enum ShelfNumberSize: Sendable, CaseIterable {
    /// 11pt — waveform rulers, note-pin timestamps, meter readout labels.
    case micro
    /// 12pt — LUFS in list rows, sidebar counts, inline measurements.
    case small
    /// 13pt — table cells, player readouts, file paths.
    case body
    /// 16pt — detail-panel stat tiles.
    case tile
    /// 18pt — project-page stat cards.
    case stat
    /// 20pt — summary stat cards (Plugins screen).
    case headline

    var pointSize: CGFloat {
        switch self {
        case .micro: 11
        case .small: 12
        case .body: 13
        case .tile: 16
        case .stat: 18
        case .headline: 20
        }
    }
}

extension View {
    func shelfFont(_ style: ShelfTextStyle) -> some View {
        font(style.font).tracking(style.tracking)
    }

    /// Monospaced styling for any view that renders a measured value.
    func shelfNumeric(_ size: ShelfNumberSize = .body, weight: Font.Weight = .regular) -> some View {
        shelfFont(.mono(size, weight: weight))
    }
}

extension Text {
    func shelfFont(_ style: ShelfTextStyle) -> Text {
        font(style.font).tracking(style.tracking)
    }

    func shelfNumeric(_ size: ShelfNumberSize = .body, weight: Font.Weight = .regular) -> Text {
        shelfFont(.mono(size, weight: weight))
    }
}

/// A measured value: BPM, key, duration, size, LUFS, count. Always monospaced.
struct ShelfNumber: View {
    private let text: String
    private let size: ShelfNumberSize
    private let weight: Font.Weight
    private let color: Color

    init(
        _ text: String,
        size: ShelfNumberSize = .body,
        weight: Font.Weight = .regular,
        color: Color = ShelfColor.text
    ) {
        self.text = text
        self.size = size
        self.weight = weight
        self.color = color
    }

    var body: some View {
        Text(text)
            .shelfNumeric(size, weight: weight)
            .foregroundStyle(color)
    }
}

/// Characters the mockup uses that have ASCII look-alikes. Using the ASCII form
/// visibly differs, so reach for these instead of typing `-`, `.` or `...`.
enum ShelfGlyph {
    static let minus = "\u{2212}"
    static let middot = "\u{00B7}"
    static let separator = " \u{00B7} "
    static let enDash = "\u{2013}"
    static let emDash = "\u{2014}"
    static let ellipsis = "\u{2026}"
    static let arrowRight = "\u{2192}"
    static let arrowLeft = "\u{2190}"
    static let arrowLeftRight = "\u{2194}"
    static let sharp = "\u{266F}"
    static let flat = "\u{266D}"
    static let times = "\u{00D7}"
    static let star = "\u{2605}"
    static let check = "\u{2713}"
    static let leftQuote = "\u{201C}"
    static let rightQuote = "\u{201D}"
    static let apostrophe = "\u{2019}"
    static let approximately = "\u{2248}"
    static let chevronDown = "\u{25BE}"
    static let empty = "\u{2014}"
}

/// Formatting for values the UI renders. Pair every one of these with
/// `ShelfNumber` or `.shelfNumeric()`.
enum ShelfFormat {
    static func bpm(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded()
            ? String(Int(rounded.rounded()))
            : String(format: "%.1f", rounded)
    }

    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return ShelfGlyph.empty }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    static func elapsed(_ position: Double, of total: Double) -> String {
        "\(duration(position)) / \(duration(total))"
    }

    static func count(_ value: Int) -> String {
        value.formatted(.number.grouping(.automatic))
    }

    static func fileSize(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file))
    }

    static func lufs(_ value: Double) -> String { "\(decimal(value, places: 1)) LUFS" }

    static func truePeak(_ value: Double) -> String { "\(decimal(value, places: 1)) dBTP" }

    static func loudnessRange(_ value: Double) -> String { "\(decimal(value, places: 1)) LU" }

    static func loudnessDelta(_ value: Double) -> String { "\(signed(value, places: 1)) LU" }

    static func correlation(_ value: Double) -> String { signed(value, places: 2) }

    /// Negative values use U+2212 MINUS SIGN, as the mockup does.
    static func decimal(_ value: Double, places: Int) -> String {
        let text = String(format: "%.\(places)f", value)
        return text.replacingOccurrences(of: "-", with: ShelfGlyph.minus)
    }

    /// Always carries an explicit sign: `+1.4`, `−0.6`, `+0.00`.
    static func signed(_ value: Double, places: Int) -> String {
        let text = decimal(value, places: places)
        return text.hasPrefix(ShelfGlyph.minus) ? text : "+\(text)"
    }

    static func joined(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: ShelfGlyph.separator)
    }
}

#Preview("Typography") {
    ScrollView {
        VStack(alignment: .leading, spacing: 10) {
            Text("Night Bus Home").shelfFont(.pageTitle)
            Text("Plugins").shelfFont(.screenHeadline)
            Text("Night Bus Home").shelfFont(.panelTitle)
            Text("All projects").shelfFont(.screenTitle)
            Text("Shelf").shelfFont(.wordmark)
            Text("Samples & plugins").shelfFont(.sectionHeading)
            Text("Body text at thirteen points").shelfFont(.body)
            Text("Emphasis body").shelfFont(.bodyEmphasis).foregroundStyle(ShelfColor.text)
            Text("Secondary meta line").shelfFont(.small).foregroundStyle(ShelfColor.muted)
            ShelfSectionLabel("Bounces")
            Text("PROJECT").shelfFont(.columnHeader).textCase(.uppercase).foregroundStyle(ShelfColor.muted)

            Divider().overlay(ShelfColor.border)

            ShelfSectionLabel("Monospaced values")
            ForEach(ShelfNumberSize.allCases, id: \.self) { size in
                HStack(spacing: 14) {
                    Text("\(Int(size.pointSize))pt")
                        .shelfFont(.microLabel)
                        .foregroundStyle(ShelfColor.muted)
                        .frame(width: 34, alignment: .leading)
                    ShelfNumber("124", size: size)
                    ShelfNumber("F\(ShelfGlyph.sharp)m", size: size)
                    ShelfNumber(ShelfFormat.duration(372), size: size)
                    ShelfNumber(ShelfFormat.lufs(-9.8), size: size)
                    ShelfNumber(ShelfFormat.fileSize(356_515_840), size: size)
                }
            }

            Divider().overlay(ShelfColor.border)

            ShelfSectionLabel("Formatters")
            VStack(alignment: .leading, spacing: 4) {
                ShelfNumber(ShelfFormat.elapsed(134, of: 372))
                ShelfNumber(ShelfFormat.truePeak(-0.6))
                ShelfNumber(ShelfFormat.loudnessDelta(1.4))
                ShelfNumber(ShelfFormat.correlation(0.42))
                ShelfNumber(ShelfFormat.count(412))
                ShelfNumber(ShelfFormat.bpm(123.5))
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .shelfTheme()
    .frame(width: 520, height: 680)
}
