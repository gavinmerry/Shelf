import Foundation
import Testing

import ShelfCore

@Suite("Plugins screen summary")
struct PluginSummaryBuilderTests {
    static let nightBusModified = Date(timeIntervalSince1970: 1_700_000_000)
    static let glasshouseModified = Date(timeIntervalSince1970: 1_700_900_000)
    static let lowlandsModified = Date(timeIntervalSince1970: 1_690_000_000)
    static let emptyModified = Date(timeIntervalSince1970: 1_701_000_000)

    static let installed: [InstalledPluginDescriptor] = [
        PluginTestData.installedAudioUnit(
            "Pro-Q 3",
            subType: "FQ3p",
            manufacturerCode: "FabF",
            vendor: "FabFilter",
            version: "3.2.7"
        ),
        PluginTestData.installedVST3("Pro-Q 3", vendor: "FabFilter", version: "3.27"),
        PluginTestData.installedVST3(
            "FASTERMASTER",
            version: "1.0",
            classIDs: [PluginTestData.fasterMasterClassID]
        ),
        PluginTestData.installedVST3("Vital", vendor: "Vital Audio", version: "1.5.5"),
        PluginTestData.installedVST3("Ozone 11", vendor: "iZotope", version: "11.0.0"),
        PluginTestData.installedVST3("TAL-NoiseMaker", vendor: "TAL", version: "4.6.1"),
        PluginTestData.installedAudioUnit(
            "AUDelay",
            type: "aufx",
            subType: "dely",
            manufacturerCode: "appl",
            vendor: "Apple"
        ),
    ]

    static let proQ3AudioUnit = PluginTestData.usedAudioUnit(
        "Pro-Q 3",
        subType: "FQ3p",
        manufacturerCode: "FabF",
        maker: "FabFilter"
    )
    static let proQ3VST3 = PluginTestData.usedVST3("Pro-Q 3", deviceType: 2, maker: "FabFilter")
    static let rc20 = PluginTestData.usedAudioUnit(
        "RC-20 Retro Color",
        type: "aufx",
        subType: "RC20",
        manufacturerCode: "XLNa",
        maker: "XLN Audio"
    )
    static let fasterMaster = PluginTestData.usedVST3(
        "FASTERMASTER",
        uid: PluginTestData.fasterMasterClassID,
        deviceType: 2
    )
    static let ozone9 = PluginTestData.usedVST3("Ozone 9", deviceType: 2, maker: "iZotope")
    static let vital = PluginTestData.usedVST3("Vital", deviceType: 1)

    static let usage: [PluginProjectUsage] = [
        PluginProjectUsage(
            projectID: "p-night-bus",
            projectName: "Night Bus Home",
            lastModified: nightBusModified,
            plugins: [
                PluginTestData.use(proQ3AudioUnit, tracks: ["Pad", "Vox chop"]),
                PluginTestData.use(rc20, tracks: ["Pad"]),
                PluginTestData.use(fasterMaster, onMainTrack: true),
            ]
        ),
        PluginProjectUsage(
            projectID: "p-glasshouse",
            projectName: "Glasshouse",
            lastModified: glasshouseModified,
            plugins: [
                PluginTestData.use(proQ3VST3, tracks: ["Keys"]),
                PluginTestData.use(rc20, tracks: ["Keys"]),
            ]
        ),
        PluginProjectUsage(
            projectID: "p-lowlands",
            projectName: "Lowlands",
            lastModified: lowlandsModified,
            plugins: [
                PluginTestData.use(ozone9, onMainTrack: true),
                PluginTestData.use(vital, tracks: ["Bass"]),
            ]
        ),
        PluginProjectUsage(
            projectID: "p-empty",
            projectName: "Empty Idea",
            lastModified: emptyModified,
            plugins: []
        ),
    ]

    private var summary: PluginLibrarySummary {
        PluginSummaryBuilder.build(usage: Self.usage, installed: Self.installed)
    }

    @Test("The four stat cards")
    func statCards() {
        #expect(summary.installedProductCount == 5)
        #expect(summary.installedSubtitle == "VST3 5 · AU 1")
        #expect(summary.usedProductCount == 5)
        #expect(summary.projectsUsingPluginsCount == 3)
        #expect(summary.totalProjectCount == 4)
        #expect(summary.usedSubtitle == "across 3 projects")
        #expect(summary.missingCount == 1)
        #expect(summary.olderVersionCount == 1)
        #expect(summary.unknownCount == 0)
        #expect(summary.neverUsedCount == 2)
    }

    @Test("One row per product, most used first, never-used last")
    func rowOrder() {
        #expect(summary.rows.map(\.name) == [
            "Pro-Q 3",
            "RC-20 Retro Color",
            "FASTERMASTER",
            "Ozone 9",
            "Vital",
            "Ozone 11",
            "TAL-NoiseMaker",
        ])
        #expect(summary.usedRows.count == 5)
    }

    @Test("A product used as both an AU and a VST3 is one row with both formats")
    func mergedFormats() throws {
        let row = try #require(summary.rows.first { $0.name == "Pro-Q 3" })
        #expect(row.status == .installed)
        #expect(row.matchKind == .audioUnitCodes)
        #expect(row.usedFormats == [.vst3, .audioUnit])
        #expect(row.installedFormats == [.vst3, .audioUnit])
        #expect(row.formatsDisplay == "VST3 · AU")
        #expect(row.projectCount == 2)
        #expect(row.projectNames == ["Night Bus Home", "Glasshouse"])
        #expect(row.trackNames == ["Pad", "Vox chop", "Keys"])
        #expect(row.instanceCount == 3)
        #expect(row.lastUsed == Self.glasshouseModified)
        #expect(row.maker == "FabFilter")
        #expect(row.kind == .effect)
        #expect(row.attentionSummaryLine == nil)
    }

    @Test("A used plugin with no installed counterpart is missing, with its projects and tracks")
    func missingPlugin() throws {
        let row = try #require(summary.rows.first { $0.name == "RC-20 Retro Color" })
        #expect(row.status == .missing)
        #expect(row.matchKind == .none)
        #expect(row.installedFormats.isEmpty)
        #expect(row.formatsDisplay == "—")
        #expect(row.makerFormatDisplay == "XLN Audio · AU")
        #expect(row.trackCount == 2)
        #expect(row.attentionSummaryLine == "Used on 2 tracks in 2 projects:")
        #expect(row.projects.map(\.trackListDisplay) == ["Pad", "Keys"])
        #expect(row.installedVersions.isEmpty)
    }

    @Test("A main-track plugin reads as the master")
    func masterTrackWording() throws {
        let row = try #require(summary.rows.first { $0.name == "Ozone 9" })
        #expect(row.status == .olderVersion)
        #expect(row.trackNames == ["Master"])
        #expect(row.usesMainTrack)
        #expect(row.attentionSummaryLine == "Used on the master of 1 project.")
        #expect(row.note == "Ozone 11 is installed; the set may need updating.")
        #expect(row.formatsDisplay == "—")
    }

    @Test("Missing on this Mac lists missing plugins and older versions, in row order")
    func needsAttention() {
        #expect(summary.needsAttentionRows.map(\.name) == ["RC-20 Retro Color", "Ozone 9"])
    }

    @Test("An installed plugin used in no project is never used")
    func neverUsed() {
        #expect(summary.neverUsed.map(\.name) == ["Ozone 11", "TAL-NoiseMaker"])
        #expect(summary.neverUsed.map(\.formatsDisplay) == ["VST3", "VST3"])
        #expect(summary.neverUsed.first?.bundlePath == "/Library/Audio/Plug-Ins/VST3/Ozone 11.vst3")
        // Matched through its sibling AU, so it is used even though no set names the VST3.
        #expect(!summary.neverUsed.contains { $0.name == "Pro-Q 3" })
        // Apple's own units are installed, but they are not the user's plugins.
        #expect(!summary.neverUsed.contains { $0.name == "AUDelay" })
    }

    @Test("Apple Audio Units can be included on request")
    func appleAudioUnitsOptIn() {
        let summary = PluginSummaryBuilder.build(
            usage: Self.usage,
            installed: Self.installed,
            options: PluginSummaryOptions(includeAppleAudioUnits: true)
        )
        #expect(summary.neverUsedCount == 3)
        #expect(summary.neverUsed.contains { $0.name == "AUDelay" })
        #expect(summary.installedSubtitle == "VST3 5 · AU 2")
        #expect(summary.installedProductCount == 6)
    }

    @Test("Filter chips")
    func filters() {
        #expect(summary.rows(matching: .all).count == 5)
        #expect(summary.rows(matching: .instruments).map(\.name) == ["Vital"])
        #expect(summary.rows(matching: .effects).count == 4)
        #expect(summary.rows(matching: .missing).count == 2)
        #expect(summary.rows(matching: .neverUsed).map(\.name) == ["Ozone 11", "TAL-NoiseMaker"])
    }

    @Test("Never-used chips overflow the way the mockup shows")
    func chips() {
        let limited = summary.neverUsedChips(limit: 1)
        #expect(limited.names == ["Ozone 11"])
        #expect(limited.overflowCount == 1)

        let all = summary.neverUsedChips(limit: 5)
        #expect(all.names == ["Ozone 11", "TAL-NoiseMaker"])
        #expect(all.overflowCount == 0)
    }

    @Test("No projects at all still reports what is installed")
    func noProjects() {
        let summary = PluginSummaryBuilder.build(usage: [], installed: Self.installed)
        #expect(summary.usedProductCount == 0)
        #expect(summary.missingCount == 0)
        #expect(summary.neverUsedCount == 5)
        #expect(summary.installedProductCount == 5)
        #expect(summary.usedRows.isEmpty)
    }

    @Test("Nothing installed never invents a format")
    func nothingInstalled() {
        let summary = PluginSummaryBuilder.build(usage: Self.usage, installed: [])
        #expect(summary.missingCount == 5)
        #expect(summary.olderVersionCount == 0)
        #expect(summary.neverUsedCount == 0)
        #expect(summary.installedSubtitle.isEmpty)
        #expect(summary.rows.allSatisfy { $0.formatsDisplay == "—" })
    }

    @Test("The same project twice does not double-count")
    func repeatedProjectIdentifier() throws {
        let usage = [
            PluginProjectUsage(
                projectID: "p-one",
                projectName: "One",
                lastModified: Self.nightBusModified,
                plugins: [
                    PluginTestData.use(Self.proQ3AudioUnit, tracks: ["Pad"]),
                    PluginTestData.use(Self.proQ3VST3, tracks: ["Pad", "Keys"]),
                ]
            )
        ]
        let summary = PluginSummaryBuilder.build(usage: usage, installed: Self.installed)
        let row = try #require(summary.rows.first { $0.name == "Pro-Q 3" })
        #expect(row.projectCount == 1)
        #expect(row.instanceCount == 3)
        #expect(row.projects.first?.trackNames == ["Pad", "Keys"])
    }
}
