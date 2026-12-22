import Foundation
import Testing

@testable import ShelfPlatform

@Suite("Installed plugin scan")
struct InstalledPluginScannerTests {
    @Test("Standard search paths cover both the system and the user plug-in folders")
    func standardSearchPaths() {
        let home = URL(fileURLWithPath: "/Users/example", isDirectory: true)
        let paths = InstalledPluginSearchPaths.standard(homeDirectory: home)

        #expect(paths.componentDirectories.map(\.path) == [
            "/Library/Audio/Plug-Ins/Components",
            "/Users/example/Library/Audio/Plug-Ins/Components"
        ])
        #expect(paths.vst3Directories.map(\.path) == [
            "/Library/Audio/Plug-Ins/VST3",
            "/Users/example/Library/Audio/Plug-Ins/VST3"
        ])
        #expect(paths.vst2Directories.map(\.path) == [
            "/Library/Audio/Plug-Ins/VST",
            "/Users/example/Library/Audio/Plug-Ins/VST"
        ])
    }

    @Test("A temp tree of bundles scans into plugins of the right formats")
    func scansTempTree() async throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        try tree.makeBundle(
            "VST3/Serum2.vst3",
            plist: ["CFBundleName": "Serum2", "CFBundleShortVersionString": "2.1.5"]
        )
        let nested = try tree.makeBundle(
            "VST3/Sonnox/Oxford Inflator.vst3",
            plist: ["CFBundleName": "Oxford Inflator", "CFBundleShortVersionString": "3.1.0"]
        )
        try tree.writeModuleInfo(
            nested,
            json: """
            {
              "Name": "Oxford Inflator",
              "Version": "3.1.0",
              "Factory Info": { "Vendor": "Sonnox", },
              "Classes": [
                { "CID": "AABBCCDDEEFF00112233445566778899", "Category": "Audio Module Class", },
                { "CID": "FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF", "Category": "Component Controller Class", },
              ],
            }
            """
        )
        try tree.makeBundle(
            "VST/Pigments.vst",
            plist: ["CFBundleName": "Pigments", "CFBundleShortVersionString": "7.0.0.6447"]
        )
        try tree.makeBundle(
            "Components/Thing.component",
            plist: [
                "CFBundleName": "Thing",
                "AudioComponents": [
                    [
                        "type": "aufx",
                        "subtype": "Thng",
                        "manufacturer": "Vndr",
                        "name": "Vendor: Thing",
                        "version": 0x0001_0200
                    ]
                ]
            ]
        )

        let scanner = InstalledPluginScanner(
            searchPaths: InstalledPluginSearchPaths(
                componentDirectories: [tree.root.appendingPathComponent("Components")],
                vst3Directories: [tree.root.appendingPathComponent("VST3")],
                vst2Directories: [tree.root.appendingPathComponent("VST")]
            ),
            includeAudioUnitRegistry: false
        )
        let result = await scanner.scan()

        let vst3 = result.plugins(ofFormat: .vst3).sorted { $0.name < $1.name }
        #expect(vst3.map(\.name) == ["Oxford Inflator", "Serum2"])
        #expect(vst3.first?.vendor == "Sonnox")
        #expect(vst3.first?.classIDs == ["AABBCCDDEEFF00112233445566778899"])
        // Serum2 has no moduleinfo.json, so no vendor is invented for it.
        #expect(vst3.last?.vendor == nil)
        #expect(vst3.last?.version == "2.1.5")

        let vst2 = result.plugins(ofFormat: .vst2)
        #expect(vst2.map(\.name) == ["Pigments"])
        #expect(vst2.first?.version == "7.0.0.6447")
        #expect(vst2.first?.classIDs.isEmpty == true)

        // The registry is off, so this unit comes purely from the bundle's plist.
        let units = result.plugins(ofFormat: .audioUnit)
        #expect(units.count == 1)
        #expect(units.first?.name == "Thing")
        #expect(units.first?.vendor == "Vendor")
        #expect(units.first?.version == "1.2.0")
        #expect(units.first?.codes?.subTypeCode == "Thng")
        #expect(units.first?.bundlePath?.hasSuffix("Thing.component") == true)
    }

    @Test("Missing search folders produce an empty scan rather than an error")
    func missingFolders() async throws {
        let scanner = InstalledPluginScanner(
            searchPaths: InstalledPluginSearchPaths(
                componentDirectories: [URL(fileURLWithPath: "/nonexistent/Components")],
                vst3Directories: [URL(fileURLWithPath: "/nonexistent/VST3")],
                vst2Directories: [URL(fileURLWithPath: "/nonexistent/VST")]
            ),
            includeAudioUnitRegistry: false
        )
        let result = await scanner.scan()
        #expect(result.plugins.isEmpty)
    }

    @Test("A malformed bundle is skipped and does not stop the scan")
    func malformedBundleDoesNotStopTheScan() async throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        try tree.makeDirectory("VST3/NoContents.vst3")
        try tree.makeBundleWithRawPlist("VST3/Garbage.vst3", plist: Data("nope".utf8))
        try tree.makeBundle("VST3/Good.vst3", plist: ["CFBundleName": "Good"])

        let scanner = InstalledPluginScanner(
            searchPaths: InstalledPluginSearchPaths(
                vst3Directories: [tree.root.appendingPathComponent("VST3")]
            ),
            includeAudioUnitRegistry: false
        )
        let result = await scanner.scan()
        #expect(result.plugins.map(\.name) == ["Good"])
    }

    @Test("A bundle already in the registry is not listed twice")
    func registryAndBundleAreMergedOnCodes() throws {
        let codes = AudioComponentCodes(
            type: OSTypeCode.value("aumf")!,
            subType: OSTypeCode.value("FQ3p")!,
            manufacturer: OSTypeCode.value("FabF")!
        )
        let registry = [
            AudioUnitComponent(
                codes: codes,
                fullName: "FabFilter: Pro-Q 3",
                version: AudioUnitVersion(packed: 197_127),
                flags: 0
            )
        ]
        let bundleInfo = PluginBundleInfo(
            bundleURL: URL(fileURLWithPath: "/Library/Audio/Plug-Ins/Components/FabFilter Pro-Q 3.component"),
            bundleName: "FabFilter Pro-Q 3",
            displayName: nil,
            shortVersion: "3.27",
            bundleVersion: "3.27",
            bundleIdentifier: "com.fabfilter.Pro-Q.AU.3",
            copyright: "Copyright © 2002-2025 FabFilter",
            audioComponents: [
                AudioComponentPlistEntry(
                    type: codes.type,
                    subType: codes.subType,
                    manufacturer: codes.manufacturer,
                    name: "FabFilter: Pro-Q 3",
                    version: 197_127
                )
            ]
        )

        let merged = InstalledPluginScanner.mergeAudioUnits(registry: registry, bundles: [bundleInfo])
        #expect(merged.plugins.count == 1)
        #expect(merged.withoutBundle == 0)

        let plugin = try #require(merged.plugins.first)
        #expect(plugin.name == "Pro-Q 3")
        #expect(plugin.vendor == "FabFilter")
        #expect(plugin.version == "3.2.7")
        #expect(plugin.bundlePath?.hasSuffix("FabFilter Pro-Q 3.component") == true)
        #expect(plugin.codes == codes)
    }

    @Test("A registry entry with no bundle on disk is still listed and counted")
    func registryEntryWithoutBundle() {
        let registry = [
            AudioUnitComponent(
                codes: AudioComponentCodes(
                    type: OSTypeCode.value("aufx")!,
                    subType: OSTypeCode.value("dely")!,
                    manufacturer: OSTypeCode.value("appl")!
                ),
                fullName: "Apple: AUDelay",
                version: AudioUnitVersion(packed: 0x0001_0000),
                flags: 0
            )
        ]
        let merged = InstalledPluginScanner.mergeAudioUnits(registry: registry, bundles: [])
        #expect(merged.plugins.count == 1)
        #expect(merged.withoutBundle == 1)
        #expect(merged.plugins.first?.bundlePath == nil)
        #expect(merged.plugins.first?.isApple == true)
    }

    @Test("A name with no manufacturer prefix is used whole")
    func unprefixedRegistryName() {
        let registry = [
            AudioUnitComponent(
                codes: AudioComponentCodes(type: 1, subType: 2, manufacturer: 3),
                fullName: "JustAName",
                version: AudioUnitVersion(packed: 0),
                flags: 0
            )
        ]
        let merged = InstalledPluginScanner.mergeAudioUnits(registry: registry, bundles: [])
        #expect(merged.plugins.first?.name == "JustAName")
        #expect(merged.plugins.first?.vendor == nil)
    }
}

@Suite("Live AudioComponent registry")
struct AudioUnitRegistryTests {
    @Test("Enumeration returns components with plausible four-char codes")
    func enumerationIsPlausible() {
        let components = AudioUnitRegistry.components()
        #expect(!components.isEmpty, "the AudioComponent registry should never be empty on macOS")

        for component in components {
            #expect(component.codes.typeCode.count == 4)
            #expect(component.codes.subTypeCode.count == 4)
            #expect(component.codes.manufacturerCode.count == 4)
        }

        // Apple ships its own units on every Mac, so some entry must be Apple's.
        #expect(components.contains { $0.isApple })
    }

    @Test("Codes round-trip through their four-char spelling")
    func codesRoundTrip() {
        for component in AudioUnitRegistry.components().prefix(50) {
            #expect(OSTypeCode.value(component.codes.typeCode) == component.codes.type)
            #expect(OSTypeCode.value(component.codes.subTypeCode) == component.codes.subType)
            #expect(OSTypeCode.value(component.codes.manufacturerCode) == component.codes.manufacturer)
        }
    }

    @Test("A full scan of the real machine completes and joins bundle paths")
    func fullScanCompletes() async {
        let result = await InstalledPluginScanner().scan()
        #expect(!result.plugins.isEmpty)

        // Every plugin found through a bundle has a path; registry-only Apple units do not.
        for plugin in result.plugins where plugin.format != .audioUnit {
            #expect(plugin.bundlePath != nil)
        }

        // The registry-to-bundle join can only be asserted where a bundle exists to join to.
        // A CI runner has Apple's built-in units in the registry and no .component bundles at
        // all, so demanding a joined path there fails for reasons that say nothing about us.
        if hasInstalledAudioUnitBundles {
            #expect(result.plugins(ofFormat: .audioUnit).contains { $0.bundlePath != nil })
        }
    }

    private var hasInstalledAudioUnitBundles: Bool {
        let roots = [
            URL(fileURLWithPath: "/Library/Audio/Plug-Ins/Components"),
            URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Audio/Plug-Ins/Components"),
        ]
        return roots.contains { root in
            let contents = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil)
            return contents?.contains { $0.pathExtension == "component" } ?? false
        }
    }
}
