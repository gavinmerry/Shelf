import ShelfCore
import SwiftUI

/// "Installed but never used" (DESIGN.md §3.4): installed products that appear in no project.
///
/// Apple's own Audio Units are excluded upstream — there are hundreds of them, and listing
/// them would bury the user's own plugins.
struct NeverUsedPluginsPanel: View {
    let products: [NeverUsedPluginProduct]

    @State private var isExpanded = false

    private static let collapsedLimit = 5
    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 6, alignment: .leading)]

    var body: some View {
        ShelfPanel("Installed but never used") {
            if products.isEmpty {
                Text("Every plugin on this Mac appears in at least one project.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                summaryLine
                chips
                footer
            }
        }
    }

    private var visible: [NeverUsedPluginProduct] {
        isExpanded ? products : Array(products.prefix(Self.collapsedLimit))
    }

    private var overflowCount: Int { max(0, products.count - visible.count) }

    private var summaryLine: some View {
        (Text(ShelfFormat.count(products.count)).shelfNumeric(.small)
            + Text(" plugins appear in no project. Removing them can speed up Live\(ShelfGlyph.apostrophe)s plugin scan.")
                .shelfFont(.small))
            .foregroundStyle(ShelfColor.text2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var chips: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 6) {
            ForEach(visible) { product in
                chip(product)
            }
            if overflowCount > 0 {
                Button { isExpanded = true } label: {
                    PluginChip.overflow("+\(overflowCount) more")
                }
                .buttonStyle(.plain)
                .help("Show every plugin that appears in no project")
            }
        }
    }

    @ViewBuilder
    private func chip(_ product: NeverUsedPluginProduct) -> some View {
        Button {
            PluginsActions.showInFinder(product.bundlePaths)
        } label: {
            PluginChip(product.name)
        }
        .buttonStyle(.plain)
        .disabled(product.bundlePaths.isEmpty)
        .help(helpText(for: product))
    }

    private func helpText(for product: NeverUsedPluginProduct) -> String {
        guard let path = product.bundlePath else {
            return "\(product.name) \(ShelfGlyph.middot) registered with macOS, but Shelf found no bundle to reveal."
        }
        return "Show \(path) in Finder"
    }

    @ViewBuilder
    private var footer: some View {
        HStack(spacing: ShelfMetrics.Spacing.l) {
            Button("Show in Finder") {
                PluginsActions.showInFinder(visible.flatMap(\.bundlePaths))
            }
            .buttonStyle(.shelfLink)
            .disabled(visible.allSatisfy { $0.bundlePaths.isEmpty })
            .help("Reveal the plugin bundles listed above")

            if isExpanded, products.count > Self.collapsedLimit {
                Button("Show fewer") { isExpanded = false }
                    .buttonStyle(.shelfLink)
            }
        }
    }
}

#Preview("Installed but never used") {
    NeverUsedPluginsPanel(products: PluginsPreviewData.summary.neverUsed)
        .padding(20)
        .shelfTheme()
        .frame(width: 400)
}
