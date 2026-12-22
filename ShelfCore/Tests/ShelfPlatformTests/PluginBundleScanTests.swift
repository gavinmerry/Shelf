import Foundation
import Testing

@testable import ShelfPlatform

@Suite("Plugin bundle discovery and Info.plist reading")
struct PluginBundleScanTests {
    @Test("A bundle nested two levels deep is found")
    func findsNestedBundles() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        try tree.makeBundle("Flat.vst3", plist: ["CFBundleName": "Flat"])
        try tree.makeBundle("Sonnox/Oxford Inflator.vst3", plist: ["CFBundleName": "Oxford Inflator"])
        try tree.makeBundle("Vendor/Sub/Deep.vst3", plist: ["CFBundleName": "Deep"])

        let found = PluginBundleLocator.bundles(withExtension: "vst3", under: tree.root)
        let names = Set(found.map(\.lastPathComponent))
        #expect(names == ["Flat.vst3", "Oxford Inflator.vst3", "Deep.vst3"])
    }

    @Test("A flat scan would miss the nested ones")
    func depthOneIsNotEnough() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        try tree.makeBundle("Flat.vst3", plist: ["CFBundleName": "Flat"])
        try tree.makeBundle("Vendor/Nested.vst3", plist: ["CFBundleName": "Nested"])

        let shallow = PluginBundleLocator.bundles(withExtension: "vst3", under: tree.root, maxDepth: 0)
        #expect(shallow.map(\.lastPathComponent) == ["Flat.vst3"])

        let deep = PluginBundleLocator.bundles(withExtension: "vst3", under: tree.root)
        #expect(deep.count == 2)
    }

    @Test("Descent stops at the bundle, so nested .vst3 folders inside one are ignored")
    func doesNotDescendIntoBundles() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        let outer = try tree.makeBundle("Outer.vst3", plist: ["CFBundleName": "Outer"])
        try FileManager.default.createDirectory(
            at: outer
                .appendingPathComponent("Contents", isDirectory: true)
                .appendingPathComponent("Resources", isDirectory: true)
                .appendingPathComponent("Decoy.vst3", isDirectory: true),
            withIntermediateDirectories: true
        )

        let found = PluginBundleLocator.bundles(withExtension: "vst3", under: tree.root)
        #expect(found.map(\.lastPathComponent) == ["Outer.vst3"])
    }

    @Test("Hidden folders and missing roots are skipped without throwing")
    func toleratesMissingAndHidden() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        try tree.makeBundle(".hidden/Secret.vst3", plist: ["CFBundleName": "Secret"])
        try tree.makeBundle("Visible.vst3", plist: ["CFBundleName": "Visible"])

        let missing = tree.root.appendingPathComponent("does-not-exist", isDirectory: true)
        let found = PluginBundleLocator.bundles(withExtension: "vst3", under: [tree.root, missing])
        #expect(found.map(\.lastPathComponent) == ["Visible.vst3"])
    }

    @Test("A symlink loop terminates")
    func symlinkLoopTerminates() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        let vendor = try tree.makeDirectory("Vendor")
        try tree.makeBundle("Vendor/Thing.vst3", plist: ["CFBundleName": "Thing"])
        try FileManager.default.createSymbolicLink(
            at: vendor.appendingPathComponent("loop", isDirectory: true),
            withDestinationURL: tree.root
        )

        let found = PluginBundleLocator.bundles(withExtension: "vst3", under: tree.root)
        #expect(found.map(\.lastPathComponent) == ["Thing.vst3"])
    }

    @Test("Info.plist name and version are read, and vendor stays optional")
    func readsInfoPlist() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        let bundle = try tree.makeBundle(
            "Serum2.vst3",
            plist: [
                "CFBundleName": "Serum2",
                "CFBundleShortVersionString": "2.1.5",
                "CFBundleVersion": "2.1.5",
                "CFBundleIdentifier": "com.xfer.serum2.VST3"
            ]
        )

        let info = try #require(PluginBundleInfoReader.read(bundleAt: bundle))
        #expect(info.bundleName == "Serum2")
        #expect(info.shortVersion == "2.1.5")
        #expect(info.bundleIdentifier == "com.xfer.serum2.VST3")
        #expect(info.copyright == nil)
        #expect(info.bestName == "Serum2")
        #expect(info.audioComponents.isEmpty)
    }

    @Test("CFBundleDisplayName wins and the file name is the last resort")
    func nameFallbacks() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        let display = try tree.makeBundle(
            "A.vst3",
            plist: ["CFBundleName": "A", "CFBundleDisplayName": "Alpha"]
        )
        #expect(PluginBundleInfoReader.read(bundleAt: display)?.bestName == "Alpha")

        let bare = try tree.makeBundle("Kickstart 2.vst3", plist: [:])
        let info = try #require(PluginBundleInfoReader.read(bundleAt: bare))
        #expect(info.bundleName == nil)
        #expect(info.bestName == "Kickstart 2")
    }

    @Test("A numeric CFBundleShortVersionString is still read as text")
    func numericVersion() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }
        let bundle = try tree.makeBundle("Odd.vst3", plist: ["CFBundleShortVersionString": 3])
        #expect(PluginBundleInfoReader.read(bundleAt: bundle)?.shortVersion == "3")
    }

    @Test("AudioComponents entries are read from four-char strings and from numbers")
    func readsAudioComponents() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        let bundle = try tree.makeBundle(
            "FabFilter Pro-Q 3.component",
            plist: [
                "CFBundleName": "FabFilter Pro-Q 3",
                "CFBundleShortVersionString": "3.27",
                "AudioComponents": [
                    [
                        "type": "aumf",
                        "subtype": "FQ3p",
                        "manufacturer": "FabF",
                        "name": "FabFilter: Pro-Q 3",
                        "version": 197_127
                    ],
                    [
                        "type": 1_635_085_670,
                        "subtype": 1_179_726_704,
                        "manufacturer": 1_180_787_270,
                        "name": "Numeric: Entry"
                    ]
                ]
            ]
        )

        let info = try #require(PluginBundleInfoReader.read(bundleAt: bundle))
        #expect(info.audioComponents.count == 2)

        let first = info.audioComponents[0]
        #expect(first.codes.typeCode == "aumf")
        #expect(first.codes.subTypeCode == "FQ3p")
        #expect(first.codes.manufacturerCode == "FabF")
        #expect(first.version == 197_127)
        #expect(AudioUnitVersion(packed: first.version!).description == "3.2.7")

        // The two entries describe the same triple, written both ways.
        #expect(info.audioComponents[1].codes == first.codes)
    }

    @Test("An unreadable or absent Info.plist yields nil, never a crash")
    func toleratesBadBundles() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        let noPlist = try tree.makeDirectory("Empty.vst3")
        #expect(PluginBundleInfoReader.read(bundleAt: noPlist) == nil)

        let garbage = try tree.makeBundleWithRawPlist(
            "Garbage.vst3",
            plist: Data("this is not a plist".utf8)
        )
        #expect(PluginBundleInfoReader.read(bundleAt: garbage) == nil)

        let arrayPlist = try PropertyListSerialization.data(
            fromPropertyList: ["not", "a", "dictionary"],
            format: .xml,
            options: 0
        )
        let wrongShape = try tree.makeBundleWithRawPlist("Array.vst3", plist: arrayPlist)
        #expect(PluginBundleInfoReader.read(bundleAt: wrongShape) == nil)

        #expect(PluginBundleInfoReader.read(bundleAt: tree.root.appendingPathComponent("Nope.vst3")) == nil)
    }

    @Test("A bundle with no moduleinfo.json just has none")
    func moduleInfoIsOptional() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }
        let bundle = try tree.makeBundle("Plain.vst3", plist: ["CFBundleName": "Plain"])
        #expect(VST3ModuleInfoReader.read(bundleAt: bundle) == nil)
    }

    @Test("A JSON5 moduleinfo.json is read from the bundle")
    func readsModuleInfoFromBundle() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }

        let bundle = try tree.makeBundle("Thing.vst3", plist: ["CFBundleName": "Thing"])
        try tree.writeModuleInfo(
            bundle,
            json: """
            {
              "Name": "Thing",
              "Version": "1.2.3",
              "Factory Info": {
                "Vendor": "Some Vendor",
              },
              "Classes": [
                {
                  "CID": "00112233445566778899AABBCCDDEEFF",
                  "Category": "Audio Module Class",
                  "Name": "Thing",
                },
              ],
            }
            """
        )

        let info = try #require(VST3ModuleInfoReader.read(bundleAt: bundle))
        #expect(info.name == "Thing")
        #expect(info.vendor == "Some Vendor")
        #expect(info.audioClassIDs == ["00112233445566778899AABBCCDDEEFF"])
    }

    @Test("A truncated moduleinfo.json is ignored rather than fatal")
    func toleratesBrokenModuleInfo() throws {
        let tree = try TempPluginTree()
        defer { tree.remove() }
        let bundle = try tree.makeBundle("Broken.vst3", plist: ["CFBundleName": "Broken"])
        try tree.writeModuleInfo(bundle, json: "{ \"Name\": \"Broken\"")
        #expect(VST3ModuleInfoReader.read(bundleAt: bundle) == nil)
    }
}
