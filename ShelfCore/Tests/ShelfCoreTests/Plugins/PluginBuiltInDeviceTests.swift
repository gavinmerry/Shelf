import Foundation
import Testing

import ShelfCore

/// The acceptance bar for Phase 1 is "no false positives". A built-in device wrongly
/// shown as a missing plugin is exactly that failure, so the `PluginDesc` rule is
/// checked here against both synthetic devices and the real fixture rather than
/// assumed to hold upstream.
@Suite("Built-in devices are never plugins")
struct PluginBuiltInDeviceTests {
    static let builtInElementNames = ["Reverb", "Delay", "Limiter", "DrumGroupDevice", "DrumCell"]

    static let devices: [ALSDevice] = [
        ALSDevice(elementName: "DrumGroupDevice", location: .track(index: 0), trackName: "DRUMS"),
        ALSDevice(elementName: "DrumCell", location: .track(index: 0), trackName: "DRUMS"),
        ALSDevice(elementName: "DrumCell", location: .track(index: 0), trackName: "DRUMS"),
        ALSDevice(
            elementName: "AuPluginDevice",
            location: .track(index: 0),
            trackName: "DRUMS",
            hasPluginDesc: true,
            plugin: PluginTestData.usedAudioUnit(
                "Pro-Q 3",
                subType: "FQ3p",
                manufacturerCode: "FabF",
                maker: "FabFilter"
            )
        ),
        ALSDevice(
            elementName: "PluginDevice",
            location: .track(index: 1),
            trackName: "7-Phase Plant",
            hasPluginDesc: true,
            plugin: PluginTestData.usedVST3("Phase Plant", deviceType: 1)
        ),
        // Renamed built-in: a UserName is not evidence of a plugin.
        ALSDevice(
            elementName: "Reverb",
            userName: "Reverb",
            location: .track(index: 2),
            trackName: "A-Reverb | EchoBoy"
        ),
        ALSDevice(elementName: "Delay", userName: "Delay", location: .track(index: 3), trackName: "B-Delay"),
        ALSDevice(elementName: "Limiter", location: .mainTrack, trackName: "Master"),
        // A PluginDesc Shelf could not decode is not evidence of anything either.
        ALSDevice(
            elementName: "PluginDevice",
            location: .track(index: 4),
            trackName: "Unreadable",
            hasPluginDesc: true,
            plugin: nil
        ),
    ]

    @Test("Only devices carrying a PluginDesc survive the filter")
    func devicesWithoutPluginDescAreDropped() {
        let plugins = PluginProjectUsage.plugins(from: Self.devices)
        #expect(plugins.map(\.name) == ["Pro-Q 3", "Phase Plant"])
        #expect(Self.devices.filter { !$0.isPlugin }.count == 6)
    }

    @Test("No built-in ever reaches the Plugins screen")
    func builtInsNeverAppearInTheSummary() {
        let usage = [
            PluginProjectUsage(
                projectID: "p-1",
                projectName: "Triple Point",
                lastModified: Date(timeIntervalSince1970: 1_700_000_000),
                devices: Self.devices
            )
        ]
        let summary = PluginSummaryBuilder.build(usage: usage, installed: [])

        #expect(summary.usedProductCount == 2)
        #expect(summary.missingCount == 2)
        for name in Self.builtInElementNames {
            #expect(!summary.rows.contains { $0.name == name }, "\(name)")
            #expect(!summary.neverUsed.contains { $0.name == name }, "\(name)")
            #expect(!summary.needsAttentionRows.contains { $0.name == name }, "\(name)")
        }
    }

    @Test("The fixture's nine built-in devices are filtered out and its four plugins are not")
    func fixtureDevices() throws {
        let document = try ALSFixtures.parseCurrentSet()

        let builtIns = document.devices.filter { !$0.isPlugin }
        #expect(Set(builtIns.map(\.elementName)) == Set(Self.builtInElementNames))
        #expect(builtIns.allSatisfy { $0.plugin == nil })

        let plugins = PluginProjectUsage.plugins(from: document.devices)
        #expect(Set(plugins.map(\.name)) == ["Pro-Q 3", "Phase Plant", "EchoBoy", "FASTERMASTER"])
        #expect(plugins.count == document.plugins.count)
    }

    @Test("The fixture matched against a plausible installed library")
    func fixtureMatching() throws {
        let document = try ALSFixtures.parseCurrentSet()
        let installed = [
            PluginTestData.installedAudioUnit(
                "Pro-Q 3",
                subType: "FQ3p",
                manufacturerCode: "FabF",
                vendor: "FabFilter",
                version: "3.2.7"
            ),
            PluginTestData.installedVST3(
                "FASTERMASTER",
                version: "1.0",
                classIDs: [PluginTestData.fasterMasterClassID]
            ),
            PluginTestData.installedVST3("phase  plant", vendor: "Kilohearts", version: "2.2.10"),
        ]
        let usage = [
            PluginProjectUsage(
                projectID: "triple-point",
                projectName: "Triple Point - UKG Idea 2",
                lastModified: Date(timeIntervalSince1970: 1_700_000_000),
                document: document
            )
        ]
        let summary = PluginSummaryBuilder.build(usage: usage, installed: installed)

        let statuses = Dictionary(
            uniqueKeysWithValues: summary.usedRows.map { ($0.name, $0.status) }
        )
        #expect(statuses["Pro-Q 3"] == .installed)
        #expect(statuses["FASTERMASTER"] == .installed)
        #expect(statuses["Phase Plant"] == .installed)
        #expect(statuses["EchoBoy"] == .missing)
        #expect(summary.missingCount == 1)
        #expect(summary.neverUsedCount == 0)

        let kinds = Dictionary(
            uniqueKeysWithValues: summary.usedRows.map { ($0.name, $0.matchKind) }
        )
        #expect(kinds["Pro-Q 3"] == .audioUnitCodes)
        #expect(kinds["FASTERMASTER"] == .vst3ClassID)
        #expect(kinds["Phase Plant"] == .name)
    }
}
