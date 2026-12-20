import Foundation
import Testing

import ShelfCore

@Suite("Plugin name normalisation")
struct PluginNameKeyTests {
    struct ExactCase: Sendable {
        let label: String
        let left: String
        let right: String
        let shouldMatch: Bool
    }

    static let exactCases: [ExactCase] = [
        .init(label: "case", left: "Phase Plant", right: "phase plant", shouldMatch: true),
        .init(label: "double space", left: "Phase Plant", right: "phase  plant", shouldMatch: true),
        .init(label: "padding", left: "Phase Plant", right: "  Phase Plant  ", shouldMatch: true),
        .init(label: "hyphen vs space", left: "Pro-Q 3", right: "Pro Q 3", shouldMatch: true),
        .init(label: "no separator before digit", left: "Pro-Q 3", right: "ProQ3", shouldMatch: true),
        .init(label: "accents", left: "Crème", right: "creme", shouldMatch: true),
        // The whole point of keeping digits: these are different products.
        .init(label: "version digits differ", left: "Ozone 9", right: "Ozone 11", shouldMatch: false),
        .init(label: "missing version", left: "Serum", right: "Serum 2", shouldMatch: false),
        .init(label: "different plugin", left: "Phase Plant", right: "Vital", shouldMatch: false),
        .init(label: "prefix only", left: "Pro-Q", right: "Pro-Q 3", shouldMatch: false),
    ]

    @Test("Exact keys agree on spelling but never on version", arguments: exactCases)
    func exactKeys(_ testCase: ExactCase) {
        let left = PluginNameKey.exact(testCase.left)
        let right = PluginNameKey.exact(testCase.right)
        #expect((left == right) == testCase.shouldMatch, "\(testCase.label): \(left) vs \(right)")
    }

    @Test("Tokens split at every letter/digit boundary")
    func tokens() {
        #expect(PluginNameKey.tokens("Pro-Q 3") == ["pro", "q", "3"])
        #expect(PluginNameKey.tokens("RC-20 Retro Color") == ["rc", "20", "retro", "color"])
        #expect(PluginNameKey.tokens("Serum2") == ["serum", "2"])
        #expect(PluginNameKey.tokens("") == [])
        #expect(PluginNameKey.tokens("   ") == [])
    }

    @Test("Empty keys for names with nothing to match on")
    func emptyKeys() {
        #expect(PluginNameKey.exact("").isEmpty)
        #expect(PluginNameKey.exact(" - / ").isEmpty)
        #expect(PluginNameKey.familyStem("") == nil)
    }

    struct FamilyCase: Sendable {
        let name: String
        let stem: String?
        let version: String?
    }

    static let familyCases: [FamilyCase] = [
        .init(name: "Ozone 9", stem: "ozone", version: "9"),
        .init(name: "Ozone 11", stem: "ozone", version: "11"),
        .init(name: "Serum", stem: "serum", version: nil),
        .init(name: "Serum 2", stem: "serum", version: "2"),
        .init(name: "Pro-Q 3", stem: "proq", version: "3"),
        // Too short to identify anything once the version is gone.
        .init(name: "EQ 8", stem: nil, version: "8"),
        .init(name: "808", stem: nil, version: "808"),
        .init(name: "RC-20 Retro Color", stem: "rc20retrocolor", version: nil),
    ]

    @Test("Family stems drop a trailing version and refuse to go too short", arguments: familyCases)
    func family(_ testCase: FamilyCase) {
        #expect(PluginNameKey.familyStem(testCase.name) == testCase.stem)
        #expect(PluginNameKey.versionToken(testCase.name) == testCase.version)
    }

    @Test("A vendor prefix is only stripped when the vendor actually matches")
    func vendorPrefix() {
        #expect(PluginNameKey.withoutVendorPrefix("FabFilter Pro-C 2", vendor: "FabFilter") == "proc2")
        #expect(PluginNameKey.withoutVendorPrefix("Pro-C 2", vendor: "FabFilter") == nil)
        #expect(PluginNameKey.withoutVendorPrefix("FabFilter Pro-C 2", vendor: "Soundtoys") == nil)
        #expect(PluginNameKey.withoutVendorPrefix("FabFilter", vendor: "FabFilter") == nil)
        #expect(PluginNameKey.withoutVendorPrefix("Pro-C 2", vendor: nil) == nil)
        // The remainder has to be long enough to mean something.
        #expect(PluginNameKey.withoutVendorPrefix("Valhalla VV", vendor: "Valhalla") == nil)
    }
}
