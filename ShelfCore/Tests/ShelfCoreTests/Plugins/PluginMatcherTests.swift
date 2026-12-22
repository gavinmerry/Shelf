import Foundation
import Testing

import ShelfCore

@Suite("Plugin matching")
struct PluginMatcherTests {
    private let matcher = PluginMatcher(installed: PluginTestData.installedLibrary)

    struct MatchCase: Sendable {
        let label: String
        let identity: ALSPluginIdentity
        let status: PluginStatus
        let matchKind: PluginMatchKind
        /// Name of an installed bundle the match must include, if any.
        let expectsInstalledNamed: String?
    }

    static let cases: [MatchCase] = [
        .init(
            label: "AU: all three codes agree",
            identity: PluginTestData.usedAudioUnit(
                "Pro-Q 3",
                subType: "FQ3p",
                manufacturerCode: "FabF",
                maker: "FabFilter"
            ),
            status: .installed,
            matchKind: .audioUnitCodes,
            expectsInstalledNamed: "Pro-Q 3"
        ),
        .init(
            label: "AU: codes beat a name that is spelled differently",
            identity: PluginTestData.usedAudioUnit(
                "FabFilter Pro-Q 3 (AU)",
                subType: "FQ3p",
                manufacturerCode: "FabF"
            ),
            status: .installed,
            matchKind: .audioUnitCodes,
            expectsInstalledNamed: "Pro-Q 3"
        ),
        .init(
            label: "AU: one code different is not a match",
            identity: PluginTestData.usedAudioUnit(
                "Twin 3",
                subType: "FQ3q",
                manufacturerCode: "FabF"
            ),
            status: .missing,
            matchKind: .none,
            expectsInstalledNamed: nil
        ),
        .init(
            label: "AU: found on disk but not in the registry is still installed",
            identity: PluginTestData.usedAudioUnit(
                "Bundle Only",
                subType: "bOnl",
                manufacturerCode: "Test"
            ),
            status: .installed,
            matchKind: .audioUnitCodes,
            expectsInstalledNamed: "Bundle Only"
        ),
        .init(
            label: "VST3: class ID agrees",
            identity: PluginTestData.usedVST3(
                "FASTERMASTER",
                uid: PluginTestData.fasterMasterClassID,
                deviceType: 2
            ),
            status: .installed,
            matchKind: .vst3ClassID,
            expectsInstalledNamed: "FASTERMASTER"
        ),
        .init(
            label: "VST3: class ID is case-insensitive and beats an unknown name",
            identity: PluginTestData.usedVST3(
                "Fastermaster Pro",
                uid: PluginTestData.fasterMasterClassID.lowercased()
            ),
            status: .installed,
            matchKind: .vst3ClassID,
            expectsInstalledNamed: "FASTERMASTER"
        ),
        .init(
            label: "VST3: name fallback across case and whitespace",
            identity: PluginTestData.usedVST3("Phase Plant", deviceType: 1),
            status: .installed,
            matchKind: .name,
            expectsInstalledNamed: "phase  plant"
        ),
        .init(
            label: "VST3: a genuinely different plugin is missing",
            identity: PluginTestData.usedVST3("Vital", deviceType: 1),
            status: .missing,
            matchKind: .none,
            expectsInstalledNamed: nil
        ),
        .init(
            label: "VST3: an unknown class ID falls back to the name",
            identity: PluginTestData.usedVST3(
                "Pro-R",
                uid: "00000000000000000000000000000000",
                maker: "FabFilter"
            ),
            status: .installed,
            matchKind: .name,
            expectsInstalledNamed: "Pro-R"
        ),
        .init(
            label: "VST2: name only",
            identity: PluginTestData.usedVST2("Kickstart 2"),
            status: .installed,
            matchKind: .name,
            expectsInstalledNamed: "Kickstart 2"
        ),
        .init(
            label: "VST2: an uninstalled name is missing",
            identity: PluginTestData.usedVST2("Nexus 4"),
            status: .missing,
            matchKind: .none,
            expectsInstalledNamed: nil
        ),
        .init(
            label: "Installed in another format counts, and says so",
            identity: PluginTestData.usedAudioUnit(
                "Kickstart 2",
                type: nil,
                subType: nil,
                manufacturerCode: nil
            ),
            status: .installed,
            matchKind: .nameOtherFormat,
            expectsInstalledNamed: "Kickstart 2"
        ),
        .init(
            label: "A vendor-prefixed bundle name still matches the set's short name",
            identity: PluginTestData.usedVST3("Pro-C 2", maker: "FabFilter"),
            status: .installed,
            matchKind: .name,
            expectsInstalledNamed: "FabFilter Pro-C 2"
        ),
        .init(
            label: "A vendor-prefixed set name still matches the short bundle name",
            identity: PluginTestData.usedAudioUnit(
                "FabFilter Pro-R",
                type: nil,
                subType: nil,
                manufacturerCode: nil,
                maker: "FabFilter"
            ),
            status: .installed,
            matchKind: .nameOtherFormat,
            expectsInstalledNamed: "Pro-R"
        ),
        .init(
            label: "Only another version of the family is installed",
            identity: PluginTestData.usedVST3("Ozone 9", maker: "iZotope"),
            status: .olderVersion,
            matchKind: .productFamily,
            expectsInstalledNamed: nil
        ),
        .init(
            label: "No name and no identifier is never called missing",
            identity: ALSPluginIdentity(format: .vst3, name: ""),
            status: .unknown,
            matchKind: .none,
            expectsInstalledNamed: nil
        ),
    ]

    @Test("Every route, including the near misses", arguments: cases)
    func matching(_ testCase: MatchCase) {
        let match = matcher.match(testCase.identity)
        #expect(match.status == testCase.status, "\(testCase.label): status")
        #expect(match.matchKind == testCase.matchKind, "\(testCase.label): kind")

        if let expected = testCase.expectsInstalledNamed {
            #expect(
                match.installed.contains { $0.name == expected },
                "\(testCase.label): expected \(expected) in \(match.installed.map(\.name))"
            )
        } else {
            #expect(match.installed.isEmpty, "\(testCase.label): expected no installed match")
        }
    }

    @Test("A near miss in any one of the three codes fails to match")
    func audioUnitNearMissInEachCode() throws {
        let index = InstalledPluginIndex(PluginTestData.installedLibrary)
        let real = try #require(
            PluginAudioUnitCodes(type: "aumf", subType: "FQ3p", manufacturer: "FabF")
        )
        #expect(index.descriptors(forCodes: real).count == 1)

        let nearMisses = [
            PluginAudioUnitCodes(type: "aufx", subType: "FQ3p", manufacturer: "FabF"),
            PluginAudioUnitCodes(type: "aumf", subType: "FQ3P", manufacturer: "FabF"),
            PluginAudioUnitCodes(type: "aumf", subType: "FQ3p", manufacturer: "Fabf"),
        ]
        for candidate in nearMisses {
            let codes = try #require(candidate)
            #expect(index.descriptors(forCodes: codes).isEmpty, "\(codes)")
        }
    }

    @Test("Partial Audio Unit codes are never usable")
    func partialCodes() {
        #expect(PluginAudioUnitCodes(type: "aumf", subType: "FQ3p", manufacturer: nil) == nil)
        #expect(PluginAudioUnitCodes(type: nil, subType: nil, manufacturer: nil) == nil)
        // Four characters exactly; a truncated code is not a code.
        #expect(PluginAudioUnitCodes(type: "aum", subType: "FQ3p", manufacturer: "FabF") == nil)

        let identity = PluginTestData.usedAudioUnit(
            "Twin 3",
            subType: "FQ3p",
            manufacturerCode: nil
        )
        #expect(matcher.match(identity).status == .missing)
    }

    @Test("An exact match also reports the product's other installed formats")
    func exactMatchReportsEveryFormat() {
        let identity = PluginTestData.usedAudioUnit(
            "Pro-Q 3",
            subType: "FQ3p",
            manufacturerCode: "FabF",
            maker: "FabFilter"
        )
        let match = matcher.match(identity)
        #expect(match.matchKind == .audioUnitCodes)
        #expect(match.installedFormats == [.vst3, .audioUnit])
        #expect(Set(match.installedVersions) == ["3.2.7", "3.27"])
    }

    @Test("Older version names the installed one and never claims a format is installed")
    func olderVersionEvidence() {
        let match = matcher.match(PluginTestData.usedVST3("Ozone 9", maker: "iZotope"))
        #expect(match.status == .olderVersion)
        #expect(match.installed.isEmpty)
        #expect(match.familyAlternatives.map(\.name) == ["Ozone 11"])
        #expect(match.installedIsNewer == true)
        #expect(match.note == "Ozone 11 is installed; the set may need updating.")
    }

    @Test("A set needing a newer version than the one installed gets the other wording")
    func olderVersionTheOtherWayRound() {
        let matcher = PluginMatcher(installed: [PluginTestData.installedVST3("Ozone 9")])
        let match = matcher.match(PluginTestData.usedVST3("Ozone 11"))
        #expect(match.status == .olderVersion)
        #expect(match.installedIsNewer == false)
        #expect(match.note == "Ozone 9 is installed, but the set needs Ozone 11.")
    }

    @Test("A placeholder device is still installed if it is installed now")
    func placeholderDoesNotDecideTheStatus() {
        let identity = PluginTestData.usedAudioUnit(
            "Pro-Q 3",
            subType: "FQ3p",
            manufacturerCode: "FabF",
            placeholder: true
        )
        let match = matcher.match(identity)
        #expect(match.status == .installed)
        #expect(match.wasPlaceholderInSet)
    }

    @Test("Kind comes from the set when it can, and from the installed codes otherwise")
    func kinds() {
        #expect(matcher.match(PluginTestData.usedVST3("Phase Plant", deviceType: 1)).kind == .instrument)
        #expect(matcher.match(PluginTestData.usedVST3("Pro-C 2", deviceType: 2, maker: "FabFilter")).kind == .effect)
        #expect(matcher.match(PluginTestData.usedVST2("Kickstart 2")).kind == .unknown)

        let viaInstalledCodes = PluginTestData.usedAudioUnit(
            "Pro-Q 3",
            type: nil,
            subType: nil,
            manufacturerCode: nil
        )
        #expect(matcher.match(viaInstalledCodes).kind == .effect)
    }

    @Test("With nothing installed, every used plugin is reported honestly")
    func emptyInstalledSet() {
        let matcher = PluginMatcher(installed: [])
        #expect(matcher.match(PluginTestData.usedVST3("Phase Plant")).status == .missing)
        #expect(matcher.match(ALSPluginIdentity(format: .vst2, name: "")).status == .unknown)
    }

    @Test("Duplicate installed entries collapse")
    func duplicateDescriptors() {
        let descriptor = PluginTestData.installedVST3("Vital", vendor: "Vital Audio")
        let index = InstalledPluginIndex([descriptor, descriptor, descriptor])
        #expect(index.plugins.count == 1)
        #expect(index.descriptors(named: "vital").count == 1)
    }
}
