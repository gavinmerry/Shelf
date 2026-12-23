import Foundation
import ShelfTestSupport
import Testing

import ShelfCore

/// The seven parser features with no fixture (GitHub #12), and the older-Live path form (#41).
///
/// These are the paths most likely to be wrong on a real library and least likely to be noticed: a
/// missed group track silently flattens the track list, and an unrecognised VST2 reads as a
/// *missing* plugin — a false positive, where "no false positives" is the Phase 1 acceptance bar
/// (DESIGN.md §10). All of it was verified by eye against the real library and never by test.
///
/// **Every test here skips until the fixture exists.** They are committed deliberately rather than
/// left as a note: `docs/capturing-fixtures.md` says exactly what to save, and dropping the folder
/// into `fixtures/` is then the whole job — these start running on their own, because the fixture
/// root is found by shape rather than by a list.
///
/// The assertions are **shape, not values**: that a group track is reported as a group with
/// children pointing at it, that a VST2 is reported as VST2 rather than as missing. Exact
/// counts go in `fixtures/README.md` once the set exists and someone can read them off, which is
/// the order the existing fixture was documented in too.
@Suite("Pending fixtures")
struct PendingFixtureTests {
    // MARK: - Where the fixtures would be

    static var featureSweepFolder: URL {
        ShelfFixtures.fixturesRoot.appendingPathComponent("Feature Sweep", isDirectory: true)
    }

    static var legacyLiveFolder: URL {
        ShelfFixtures.fixturesRoot.appendingPathComponent("Legacy Live", isDirectory: true)
    }

    /// The `.als` directly inside a fixture folder, whatever it is called — the set's name is the
    /// project's name and should not have to be repeated here.
    static func setFile(in folder: URL) -> URL? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            return nil
        }
        return names
            .filter { $0.hasSuffix(".als") }
            .sorted()
            .first
            .map(folder.appendingPathComponent)
    }

    static var featureSweepExists: Bool { setFile(in: featureSweepFolder) != nil }
    static var legacyLiveExists: Bool { setFile(in: legacyLiveFolder) != nil }

    static func featureSweep() throws -> ALSDocument {
        try ALSParser.parse(fileURL: #require(setFile(in: featureSweepFolder)))
    }

    // MARK: - The Live 12 feature sweep

    @Test(
        "Grouped tracks are reported as grouped",
        .enabled(if: PendingFixtureTests.featureSweepExists))
    func groupedTracksParse() throws {
        let document = try Self.featureSweep()

        let groups = document.tracks.filter { $0.kind == .group }
        #expect(!groups.isEmpty, "The fixture is meant to contain a group track")

        // The relationship, not the count: a child points at its group by id, and that is what the
        // project page indents by.
        let groupIDs = Set(groups.compactMap(\.id))
        let children = document.tracks.filter { track in
            guard let parent = track.trackGroupId else { return false }
            return groupIDs.contains(parent)
        }
        #expect(children.count >= 2, "The group should contain two tracks")
        #expect(children.allSatisfy { $0.isGrouped })

        // A track outside a group must not claim to be in one. `-1` is Live's "no group".
        let ungrouped = document.tracks.filter { !$0.isGrouped }
        #expect(ungrouped.allSatisfy { ($0.trackGroupId ?? -1) == -1 })
    }

    @Test(
        "A frozen track parses without inventing clips",
        .enabled(if: PendingFixtureTests.featureSweepExists))
    func frozenTracksParse() throws {
        let document = try Self.featureSweep()

        // The open question is whether freezing produces phantom clips. Freeze files live beside
        // the set and are not sample references, so a frozen track must not add any.
        #expect(document.trackCount > 0)
        #expect(
            document.sampleRefs.allSatisfy { ($0.path ?? "").contains("/Freeze") == false },
            "A freeze file should not be reported as a sample reference")
    }

    @Test(
        "A plugin nested inside a rack is found",
        .enabled(if: PendingFixtureTests.featureSweepExists))
    func pluginsInsideRacksAreFound() throws {
        let document = try Self.featureSweep()

        // The existing fixture's Pro-Q 3 is a *sibling* of a Drum Rack, so this is the first time
        // the device-tree walk's descent through a rack is proven.
        #expect(!document.plugins.isEmpty, "The fixture is meant to contain a plugin in a rack")
    }

    @Test(
        "A VST2 plugin is reported as VST2, not as missing",
        .enabled(if: PendingFixtureTests.featureSweepExists))
    func vst2PluginsAreRecognised() throws {
        let document = try Self.featureSweep()

        let vst2 = document.plugins.filter { $0.format == .vst2 }
        #expect(!vst2.isEmpty, "The fixture is meant to contain a VST2 instance")
        // The failure that matters is a VST2 parsed with no name, which matches nothing installed
        // and is then reported as a missing plugin — a false positive.
        #expect(vst2.allSatisfy { !$0.name.isEmpty })
    }

    @Test(
        "Pack and Core Library samples resolve by their own route",
        .enabled(if: PendingFixtureTests.featureSweepExists))
    func packAndCoreLibrarySamplesParse() throws {
        let document = try Self.featureSweep()

        // `RelativePathType` 1, 5 and 7 have only ever been seen on non-sample FileRefs, so the
        // resolve order for them is inferred. This records what a real set actually uses.
        let types = Set(document.sampleRefs.compactMap(\.relativePathType))
        #expect(!types.isEmpty)
        #expect(
            types.contains(where: { [1, 5, 7].contains($0) }),
            "Expected a Pack or Core Library reference; saw types \(types.sorted())")
    }

    @Test(
        "A known scale round-trips through the scale-index table",
        .enabled(if: PendingFixtureTests.featureSweepExists))
    func aKnownScaleRoundTrips() throws {
        let document = try Self.featureSweep()

        let key = try #require(document.key, "The fixture is meant to be saved in a known scale")
        // DESIGN.md §11: the scale-index table in §4.3 is answered but never round-tripped. Saving
        // in G Minor is suggested precisely because neither the root nor the scale is index 0, so
        // an off-by-one cannot hide.
        #expect(key.root != 0 || key.scaleIndex != 0, """
            Save the fixture in a scale where neither the root nor the scale is index 0 — \
            G Minor — or this proves nothing. Got \(key.displayName).
            """)
        #expect(!key.rootName.isEmpty)
        #expect(!key.scaleName.isEmpty)
    }

    // MARK: - The older Live set

    @Test(
        "An older Live set parses at all",
        .enabled(if: PendingFixtureTests.legacyLiveExists))
    func anOlderLiveSetParses() throws {
        let url = try #require(Self.setFile(in: Self.legacyLiveFolder))
        let document = try ALSParser.parse(fileURL: url)

        let creator = try #require(document.version.creator)
        #expect(
            creator.contains("10") || creator.contains("11"),
            "fixtures/Legacy Live should hold a Live 10 or 11 set, not \(creator)")
        #expect(document.trackCount > 0, "MasterTrack vs MainTrack should not lose every track")
        #expect(!document.sampleRefs.isEmpty, "The set should reference at least one sample")
    }

    /// Settles the open question behind #41: whether older Live *actually* writes the nested
    /// `PathElement` form. Shelf detects and refuses it either way, and
    /// `ALSLegacyNestedPathTests` proves the detection against a synthesised set — but this is the
    /// only thing that can confirm the form exists in the wild.
    ///
    /// Either result is useful, so this records rather than asserts: if a real older set turns out
    /// to use flat attributes too, #41's refusal is dead code worth deleting.
    @Test(
        "Record whether an older Live set uses the nested path form",
        .enabled(if: PendingFixtureTests.legacyLiveExists))
    func recordWhetherOlderLiveUsesNestedPaths() throws {
        let url = try #require(Self.setFile(in: Self.legacyLiveFolder))
        let xml = try ALSGunzip.decompressIfNeeded(Data(contentsOf: url))
        let map = try ALSFileRefLocator.locate(xml: xml)

        let nested = map.legacyNestedPathSiteIndices
        print("""
            [shelf] LEGACY-FORM \(url.lastPathComponent): \
            \(map.sites.count) sample references, \(nested.count) using the nested PathElement form
            """)
        // Only the scan succeeding is asserted. Which form it uses is the finding.
        #expect(map.sites.count > 0)
    }
}
