import SwiftUI

enum ShelfSeverity: Sendable, CaseIterable, Hashable {
    case danger
    case warning
    case ok
    case info
    case neutral

    var colors: ShelfColorPair {
        switch self {
        case .danger: ShelfColor.danger
        case .warning: ShelfColor.warning
        case .ok: ShelfColor.ok
        case .info: ShelfColor.info
        case .neutral: ShelfColor.neutral
        }
    }
}

/// Every warning or health state Shelf shows about a project, a plugin or a
/// copy of an archive. Each case already knows its wording, colour and symbol.
enum ShelfHealth: Sendable, Hashable {
    case missingSamples(Int)
    case missingPlugins(Int)
    /// Muted with no count (the Library's `All found` cell); green with one
    /// (the Project page's `All 412 samples found`). That split is deliberate:
    /// green appears exactly once across the mockup.
    case allSamplesFound(Int?)
    case inArchiveZip
    case changedSinceBackup
    case neverBackedUp
    case backedUp(String)
    case readyToArchive
    case verified(String?)
    case syncing
    case installed
    case notInstalled
    case olderVersion
    case noBounce
    case duplicateSamples
    case custom(text: String, severity: ShelfSeverity, symbol: String?)

    var text: String {
        switch self {
        case let .missingSamples(count):
            count == 1 ? "1 missing" : "\(count) missing"
        case let .missingPlugins(count):
            count == 1 ? "1 plugin missing" : "\(count) plugins missing"
        case let .allSamplesFound(count):
            count.map { "All \($0) samples found" } ?? "All found"
        case .inArchiveZip:
            "In archive zip"
        case .changedSinceBackup:
            "Changed since backup"
        case .neverBackedUp:
            "Never"
        case let .backedUp(when):
            when
        case .readyToArchive:
            "Ready to archive"
        case let .verified(when):
            when.map { "\(ShelfGlyph.check) verified \($0)" } ?? "\(ShelfGlyph.check) verified"
        case .syncing:
            "Syncing"
        case .installed:
            "Installed"
        case .notInstalled:
            "Missing"
        case .olderVersion:
            "Older version"
        case .noBounce:
            "No bounce yet"
        case .duplicateSamples:
            "Duplicate samples"
        case let .custom(text, _, _):
            text
        }
    }

    var severity: ShelfSeverity {
        switch self {
        case .missingSamples, .missingPlugins, .neverBackedUp, .notInstalled:
            .danger
        case .changedSinceBackup, .olderVersion, .duplicateSamples, .syncing:
            .warning
        case let .allSamplesFound(count):
            count == nil ? .neutral : .ok
        case .verified, .installed:
            .ok
        case .readyToArchive:
            .info
        case .inArchiveZip, .backedUp, .noBounce:
            .neutral
        case let .custom(_, severity, _):
            severity
        }
    }

    var symbol: String? {
        switch self {
        case .missingSamples, .missingPlugins, .notInstalled: "exclamationmark.triangle.fill"
        case .neverBackedUp: "xmark.circle.fill"
        case .changedSinceBackup: "clock.badge.exclamationmark.fill"
        case .allSamplesFound, .installed: "checkmark.circle.fill"
        case .readyToArchive: "archivebox.fill"
        case .syncing: "arrow.triangle.2.circlepath"
        case .olderVersion: "arrow.up.circle.fill"
        case .duplicateSamples: "doc.on.doc.fill"
        case .noBounce: "waveform.slash"
        case .inArchiveZip, .backedUp, .verified: nil
        case let .custom(_, _, symbol): symbol
        }
    }
}

/// `.filled` is the pill the mockup uses in Status columns and on archive
/// destinations. `.plain` is the bare coloured text used in the Library's
/// Samples and Backup cells, which are prose, not pills.
enum ShelfBadgeStyle: Sendable {
    case filled
    case plain
}

struct HealthBadge: View {
    private let health: ShelfHealth
    private let style: ShelfBadgeStyle
    private let showsSymbol: Bool
    private let size: ShelfPillSize

    /// `showsSymbol` is off by default because no badge in the mockup carries
    /// an icon; turn it on for the Project health cards.
    init(
        _ health: ShelfHealth,
        style: ShelfBadgeStyle = .filled,
        showsSymbol: Bool = false,
        size: ShelfPillSize = .compact
    ) {
        self.health = health
        self.style = style
        self.showsSymbol = showsSymbol
        self.size = size
    }

    var body: some View {
        let colors = health.severity.colors
        HStack(spacing: 4) {
            if showsSymbol, let symbol = health.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(health.text)
                .shelfFont(.smallEmphasis)
        }
        .foregroundStyle(colors.foreground)
        .padding(.horizontal, style == .filled ? size.horizontalPadding : 0)
        .padding(.vertical, style == .filled ? size.verticalPadding : 0)
        .background {
            if style == .filled {
                Capsule(style: .continuous).fill(colors.background)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(health.text)
    }
}

#Preview("Health badges") {
    let all: [ShelfHealth] = [
        .missingSamples(3), .missingPlugins(2), .notInstalled,
        .changedSinceBackup, .olderVersion, .duplicateSamples, .syncing,
        .allSamplesFound(412), .allSamplesFound(nil), .verified("19 Nov"), .installed,
        .readyToArchive,
        .inArchiveZip, .backedUp("Today 07:00"), .neverBackedUp, .noBounce,
        .custom(text: "On NAS + cloud", severity: .neutral, symbol: nil),
    ]
    return VStack(alignment: .leading, spacing: 18) {
        VStack(alignment: .leading, spacing: 8) {
            ShelfSectionLabel("Filled")
            FlowPreviewRow(items: all) { HealthBadge($0) }
        }
        VStack(alignment: .leading, spacing: 8) {
            ShelfSectionLabel("Plain (table cells)")
            FlowPreviewRow(items: all) { HealthBadge($0, style: .plain) }
        }
        VStack(alignment: .leading, spacing: 8) {
            ShelfSectionLabel("With symbols (health cards)")
            FlowPreviewRow(items: all) { HealthBadge($0, showsSymbol: true) }
        }
    }
    .padding(20)
    .shelfTheme()
    .frame(width: 640)
}

private struct FlowPreviewRow<Item: Hashable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(stride(from: 0, to: items.count, by: 4)), id: \.self) { start in
                HStack(spacing: 8) {
                    ForEach(items[start..<min(start + 4, items.count)], id: \.self) { item in
                        content(item)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}
