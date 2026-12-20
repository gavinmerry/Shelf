import ShelfCore
import SwiftUI

/// "Samples & plugins" (DESIGN.md §3.2): how many samples the current set uses, where they
/// live, and the plugin chips with instance counts.
struct ProjectSamplesPanel: View {
    @Environment(AppModel.self) private var model

    let detail: ProjectDetail

    var body: some View {
        ShelfPanel("Samples & plugins", accessory: { badge }) {
            if !detail.isLoaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity)
            } else {
                Group {
                    counts
                    pluginChips
                    footnotes
                }
            }
        }
    }

    // MARK: - Header badge

    @ViewBuilder
    private var badge: some View {
        if detail.isLoaded {
            if detail.missingSampleCount > 0 {
                HealthBadge(.missingSamples(detail.missingSampleCount), style: .plain)
            } else if detail.sampleCount > 0 {
                HealthBadge(.allSamplesFound(detail.sampleCount), style: .plain)
            } else {
                HealthBadge(
                    .custom(text: "No samples", severity: .neutral, symbol: nil),
                    style: .plain)
            }
        }
    }

    // MARK: - Counts

    private var counts: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 104), spacing: ShelfMetrics.Spacing.s,
                               alignment: .top)],
            alignment: .leading,
            spacing: ShelfMetrics.Spacing.s
        ) {
            ShelfStatTile(
                label: "Samples used",
                value: ShelfFormat.count(detail.sampleCount),
                valueSize: .body)
            ShelfStatTile(
                label: "From your library",
                value: ShelfFormat.count(detail.librarySampleCount),
                valueSize: .body)
            ShelfStatTile(
                label: "In project folder",
                value: inProjectValue,
                valueSize: .body)
            if detail.packSampleCount > 0 {
                ShelfStatTile(
                    label: "From packs",
                    value: ShelfFormat.count(detail.packSampleCount),
                    valueSize: .body)
            }
        }
    }

    private var inProjectValue: String {
        let count = ShelfFormat.count(detail.inProjectSampleCount)
        guard detail.inProjectSampleBytes > 0 else { return count }
        return "\(count)\(ShelfGlyph.separator)\(ShelfFormat.fileSize(detail.inProjectSampleBytes))"
    }

    // MARK: - Plugins

    @ViewBuilder
    private var pluginChips: some View {
        if detail.pluginUses.isEmpty, detail.liveDeviceNames.isEmpty {
            Text("This set uses no plugins.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        } else {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 110), spacing: ShelfMetrics.Spacing.s,
                                   alignment: .leading)],
                alignment: .leading,
                spacing: ShelfMetrics.Spacing.s
            ) {
                ForEach(detail.pluginUses) { use in
                    chip(for: use)
                }
                if !detail.liveDeviceNames.isEmpty {
                    PluginChip.overflow("+\(detail.liveDeviceNames.count) Live devices")
                        .help(detail.liveDeviceNames.joined(separator: ", "))
                }
            }
        }
    }

    private func chip(for use: PluginUseRecord) -> some View {
        let missing = isMissing(use)
        return PluginChip(
            use.name,
            instanceCount: missing ? nil : use.count,
            isMissing: missing)
    }

    /// Nil availability means the installed-plugin scan has not been read yet, which is not
    /// the same as "nothing is missing" — nothing is marked red until it is known.
    private func isMissing(_ use: PluginUseRecord) -> Bool {
        guard let availability = model.pluginAvailability, availability.hasInstalledPlugins
        else { return false }
        return !availability.isInstalled(use)
    }

    // MARK: - Footnotes

    private var footnotes: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            note("Library samples stay where they are while you work. They\(ShelfGlyph.apostrophe)re only copied in when you archive.")
            note("Backups arrive in Phase 2, so nothing has been backed up yet.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .shelfFont(.small)
            .foregroundStyle(ShelfColor.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}
