import Foundation
import ShelfCore

/// Sample data for the `#Preview`s in this folder only. Nothing here is ever rendered by the
/// running app: the screen shows the real scan or an empty state, never a stand-in.
enum PluginsPreviewData {
    static let summary = PluginLibrarySummary(
        rows: usedRows + neverUsedRows,
        neverUsed: neverUsedProducts,
        installedProductCount: 64,
        installedByFormat: [
            PluginFormatCount(format: .vst3, count: 41),
            PluginFormatCount(format: .audioUnit, count: 52),
            PluginFormatCount(format: .vst2, count: 18),
        ],
        usedProductCount: usedRows.count,
        projectsUsingPluginsCount: 148,
        totalProjectCount: 152,
        missingCount: 1,
        olderVersionCount: 1,
        unknownCount: 1,
        neverUsedCount: neverUsedProducts.count)

    private static func date(hoursAgo: Double) -> Date {
        Date().addingTimeInterval(-hoursAgo * 3600)
    }

    private static let usedRows: [PluginRow] = [
        PluginRow(
            id: "name:proq3",
            name: "Pro-Q 3",
            maker: "FabFilter",
            kind: .effect,
            status: .installed,
            matchKind: .audioUnitCodes,
            usedFormats: [.vst3, .audioUnit],
            installedFormats: [.vst3, .audioUnit],
            projects: [
                PluginProjectReference(id: "1", name: "Night Bus Home", trackNames: ["Pad", "Master"]),
                PluginProjectReference(id: "2", name: "Glasshouse", trackNames: ["Keys"]),
            ],
            instanceCount: 11,
            lastUsed: date(hoursAgo: 2)),
        PluginRow(
            id: "name:serum",
            name: "Serum",
            maker: "Xfer Records",
            kind: .instrument,
            status: .installed,
            matchKind: .name,
            usedFormats: [.vst3],
            installedFormats: [.vst3, .audioUnit],
            projects: [PluginProjectReference(id: "1", name: "Night Bus Home", trackNames: ["Bass"])],
            instanceCount: 3,
            lastUsed: date(hoursAgo: 2)),
        PluginRow(
            id: "name:rc20",
            name: "RC-20 Retro Color",
            maker: "XLN Audio",
            kind: .effect,
            status: .missing,
            usedFormats: [.audioUnit],
            projects: [
                PluginProjectReference(
                    id: "1",
                    name: "Night Bus Home",
                    trackNames: ["Pad", "Vox chop", "Master"]),
                PluginProjectReference(id: "2", name: "Glasshouse", trackNames: ["Keys"]),
            ],
            instanceCount: 4,
            lastUsed: date(hoursAgo: 2)),
        PluginRow(
            id: "name:ozone9",
            name: "Ozone 9",
            maker: "iZotope",
            kind: .effect,
            status: .olderVersion,
            matchKind: .productFamily,
            usedFormats: [.vst3],
            projects: [PluginProjectReference(id: "3", name: "Lowlands", trackNames: ["Master"])],
            instanceCount: 1,
            lastUsed: date(hoursAgo: 24 * 40),
            note: "Ozone 11 is installed; the set may need updating."),
        PluginRow(
            id: "identity:vst3|unnamed",
            name: "Unnamed device",
            kind: .unknown,
            status: .unknown,
            usedFormats: [.vst2],
            projects: [PluginProjectReference(id: "3", name: "Lowlands", trackNames: ["Drums"])],
            instanceCount: 1,
            lastUsed: date(hoursAgo: 24 * 9)),
    ]

    private static let neverUsedProducts: [NeverUsedPluginProduct] = [
        NeverUsedPluginProduct(
            id: "talnoisemaker",
            name: "TAL-NoiseMaker",
            maker: "TAL",
            formats: [.vst3],
            bundlePaths: ["/Library/Audio/Plug-Ins/VST3/TAL-NoiseMaker.vst3"]),
        NeverUsedPluginProduct(
            id: "vital",
            name: "Vital",
            formats: [.vst3, .audioUnit],
            bundlePaths: ["/Library/Audio/Plug-Ins/VST3/Vital.vst3"]),
        NeverUsedPluginProduct(
            id: "ott",
            name: "OTT",
            maker: "Xfer Records",
            formats: [.vst2],
            bundlePaths: ["/Library/Audio/Plug-Ins/VST/OTT.vst"]),
        NeverUsedPluginProduct(id: "surgext", name: "Surge XT", formats: [.vst3]),
        NeverUsedPluginProduct(id: "dexed", name: "Dexed", formats: [.audioUnit]),
        NeverUsedPluginProduct(id: "tyrell", name: "TyrellN6", maker: "u-he", formats: [.vst3]),
    ]

    private static let neverUsedRows: [PluginRow] = neverUsedProducts.map { product in
        PluginRow(
            id: "never-used:\(product.id)",
            name: product.name,
            maker: product.maker,
            status: .installed,
            installedFormats: product.formats,
            bundlePaths: product.bundlePaths)
    }
}
