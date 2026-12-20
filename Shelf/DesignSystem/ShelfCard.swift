import SwiftUI

/// A container at one of the mockup's surface levels. Defaults to `.panel`
/// (`#16171B`, 1px `#25272D`, radius 12, padding 18).
struct ShelfCard<Content: View>: View {
    private let surface: ShelfSurface
    private let padding: CGFloat
    private let spacing: CGFloat
    private let content: () -> Content

    init(
        _ surface: ShelfSurface = .panel,
        padding: CGFloat? = nil,
        spacing: CGFloat = ShelfMetrics.Spacing.l,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.surface = surface
        self.padding = padding ?? surface.padding
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .shelfSurface(surface)
    }
}

/// A `.panel` card with the standard 15/600 heading, optional subtitle and an
/// optional trailing accessory on the heading row.
struct ShelfPanel<Accessory: View, Content: View>: View {
    private let title: String
    private let subtitle: String?
    private let accessory: () -> Accessory
    private let content: () -> Content

    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder accessory: @escaping () -> Accessory,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        ShelfCard(.panel) {
            ShelfSectionHeader(title, subtitle: subtitle, accessory: accessory)
            content()
        }
    }
}

extension ShelfPanel where Accessory == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(title, subtitle: subtitle, accessory: { EmptyView() }, content: content)
    }
}

/// 15/600 heading with an optional 12pt muted subtitle and trailing accessory.
struct ShelfSectionHeader<Accessory: View>: View {
    private let title: String
    private let subtitle: String?
    private let accessory: () -> Accessory

    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder accessory: @escaping () -> Accessory
    ) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: ShelfMetrics.Spacing.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .shelfFont(.sectionHeading)
                    .foregroundStyle(ShelfColor.text)
                if let subtitle {
                    Text(subtitle)
                        .shelfFont(.small)
                        .foregroundStyle(ShelfColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            accessory()
        }
        .accessibilityAddTraits(.isHeader)
    }
}

extension ShelfSectionHeader where Accessory == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle, accessory: { EmptyView() })
    }
}

/// 11/600 uppercase with 0.08em tracking — `BOUNCES`, `NOTES`, `LIBRARY`.
struct ShelfSectionLabel: View {
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .shelfFont(.sectionLabel)
            .textCase(.uppercase)
            .foregroundStyle(ShelfColor.muted)
            .accessibilityAddTraits(.isHeader)
    }
}

/// 11/600 uppercase with 0.06em tracking — table column headings.
struct ShelfColumnHeader: View {
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .shelfFont(.columnHeader)
            .textCase(.uppercase)
            .foregroundStyle(ShelfColor.muted)
    }
}

#Preview("Cards and headers") {
    ScrollView {
        VStack(alignment: .leading, spacing: 20) {
            ShelfPanel("Samples & plugins", accessory: {
                HealthBadge(.allSamplesFound(412), style: .plain)
            }) {
                HStack(spacing: 10) {
                    ShelfStatTile(label: "Samples used", value: "412")
                    ShelfStatTile(label: "From your library", value: "389")
                    ShelfStatTile(label: "In project folder", value: "23 \(ShelfGlyph.middot) 340 MB")
                }
                HStack(spacing: 6) {
                    PluginChip("Serum", instanceCount: 3)
                    PluginChip("RC-20", isMissing: true)
                }
            }

            ShelfPanel("Set versions", subtitle: "Grouped by project folder") {
                ShelfStatRow(label: "Night Bus Home v4.als", value: "Today 08:41", isNumeric: false)
                ShelfDivider()
                ShelfStatRow(label: "Night Bus Home v3.als", value: "2 Nov", isNumeric: false)
            }

            HStack(spacing: 10) {
                ShelfCard(.card) {
                    ShelfStatTile(label: "BPM", value: "124", detail: "from the set", valueSize: .stat, surface: .plain)
                }
                ShelfCard(.card) {
                    ShelfStatTile(label: "Key", value: "F\(ShelfGlyph.sharp) minor", detail: "from Scale Mode", valueSize: .stat, surface: .plain)
                }
            }

            ShelfCard(.sunken, padding: 12) {
                Text("Sunken audio surface").shelfFont(.small).foregroundStyle(ShelfColor.muted)
            }
        }
        .padding(20)
    }
    .shelfTheme()
    .frame(width: 620, height: 620)
}
