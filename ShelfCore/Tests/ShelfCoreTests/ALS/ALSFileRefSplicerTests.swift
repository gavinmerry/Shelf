import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

@Suite("Splicing sample FileRef values")
struct ALSFileRefSplicerTests {
    // MARK: - Scratch documents

    private func makeSet(_ body: String) -> Data {
        Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Ableton MajorVersion="5" MinorVersion="12.0_12402" Creator="Ableton Live 12.4.17">
            \t<LiveSet>
            \(body)
            \t</LiveSet>
            </Ableton>
            """.utf8)
    }

    private func makeSampleRef(relativePath: String, path: String) -> String {
        """
        \t\t<SampleRef Id="0">
        \t\t\t<FileRef>
        \t\t\t\t<RelativePathType Value="3" />
        \t\t\t\t<RelativePath Value="\(relativePath)" />
        \t\t\t\t<Path Value="\(path)" />
        \t\t\t\t<OriginalFileSize Value="48404" />
        \t\t\t\t<OriginalCrc Value="40953" />
        \t\t\t</FileRef>
        \t\t</SampleRef>
        """
    }

    private func decompressedXML(of setURL: URL) throws -> Data {
        try ALSGunzip.decompressIfNeeded(Data(contentsOf: setURL))
    }

    /// Every site asked to write back exactly what it already holds.
    private func noOpEdits(for map: ALSFileRefMap) throws -> [ALSFileRefEdit] {
        var edits: [ALSFileRefEdit] = []
        for site in map.sites {
            let located = try #require(site.relativePathType)
            let type: Int = try #require(Int(located.value))
            edits.append(ALSFileRefEdit(
                index: site.index,
                relativePathType: type,
                relativePath: try #require(site.relativePath).value,
                path: try #require(site.path).value))
        }
        return edits
    }

    // MARK: - Leaving bytes alone

    @Test("An empty edit list gives back the same bytes", arguments: ALSFixtures.allSetsOldestFirst)
    func noEditsIsByteIdentical(setURL: URL) throws {
        let xml = try decompressedXML(of: setURL)
        #expect(try ALSFileRefSplicer.splice(xml: xml, edits: []) == xml)
    }

    /// The acceptance bar in DESIGN.md §10: every fixture set survives a rewrite and still parses
    /// to the same values. The bytes match too, because no fixture value needs escaping — a path
    /// containing `&` would legitimately come back as `&amp;`.
    @Test(
        "Rewriting every site with its own value changes nothing at all",
        arguments: ALSFixtures.allSetsOldestFirst)
    func aNoOpRewriteIsByteIdentical(setURL: URL) throws {
        let xml = try decompressedXML(of: setURL)
        let map = try ALSFileRefLocator.locate(xml: xml)
        let before = try ALSParser.parse(xml: xml)

        let spliced = try ALSFileRefSplicer.splice(xml: xml, edits: try noOpEdits(for: map))

        #expect(spliced == xml)
        let after = try ALSParser.parse(xml: spliced)
        #expect(after == before)
    }

    /// Same-length replacements, so nothing after the edit shifts and the comparison is a plain
    /// byte-for-byte diff of the decompressed XML.
    @Test("A one-site edit changes that site's value bytes and nothing else")
    func oneSiteEditTouchesOneSite() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        let map = try ALSFileRefLocator.locate(xml: xml)
        let site = map.sites[0]
        let type = try #require(site.relativePathType)
        let relative = try #require(site.relativePath)
        let path = try #require(site.path)
        #expect(type.value == "3")

        let spliced = try ALSFileRefSplicer.splice(xml: xml, edits: [
            ALSFileRefEdit(
                index: 0,
                relativePathType: 6,
                relativePath: String(repeating: "x", count: relative.value.utf8.count),
                path: "/" + String(repeating: "y", count: path.value.utf8.count - 1)),
        ])

        #expect(spliced.count == xml.count)
        let before = [UInt8](xml)
        let after = [UInt8](spliced)
        let edited = [type.range, relative.range, path.range]
        var changed = 0
        for offset in before.indices where before[offset] != after[offset] {
            changed += 1
            #expect(
                edited.contains { $0.contains(offset) },
                "byte \(offset) changed outside the edited values")
        }
        #expect(changed > 0)

        // The other eleven sites still read exactly as Live wrote them.
        let reparsed = try ALSParser.parse(xml: spliced)
        let original = try ALSParser.parse(xml: xml)
        #expect(Array(reparsed.sampleRefs.dropFirst()) == Array(original.sampleRefs.dropFirst()))
    }

    @Test("Only the three named fields move: OriginalFileSize and OriginalCrc are left alone")
    func theOriginalFileFieldsAreNeverTouched() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        let before = try ALSParser.parse(xml: xml)

        let spliced = try ALSFileRefSplicer.splice(xml: xml, edits: [
            ALSFileRefEdit(index: 3, relativePathType: 3, relativePath: "Samples/Collected/x.wav",
                           path: "/staging/Samples/Collected/x.wav"),
        ])

        let after = try ALSParser.parse(xml: spliced)
        #expect(after.sampleRefs[3].originalFileSize == before.sampleRefs[3].originalFileSize)
        #expect(after.sampleRefs[3].originalCrc == before.sampleRefs[3].originalCrc)
        #expect(after.sampleRefs[3].sourceHint == before.sampleRefs[3].sourceHint)
        #expect(after.sampleRefs[3].type == before.sampleRefs[3].type)
    }

    // MARK: - The gate

    /// Cross-assignment: site A is handed site B's value and vice versa. Both edits are applied to
    /// real value ranges, so the result is valid XML with the same number of samples — and one
    /// sample pointing at another sample's audio.
    private static let crossAssigning: ALSFileRefSplicer.Rewriter = { xml, replacements in
        var crossed = replacements
        if crossed.count == 2 {
            let first = crossed[0].bytes
            crossed[0].bytes = crossed[1].bytes
            crossed[1].bytes = first
        }
        return ALSFileRefSplicer.rewriteHighestOffsetFirst(xml, crossed)
    }

    @Test("Swapping two sites' edits is caught")
    func swappedEditsThrow() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        let edits = [
            ALSFileRefEdit(index: 0, path: "/staging/Samples/Collected/a.wav"),
            ALSFileRefEdit(index: 1, path: "/staging/Samples/Collected/b.wav"),
        ]

        let expected = ALSFileRefSpliceError.verificationFailed(
            index: 0,
            field: .path,
            expected: "/staging/Samples/Collected/a.wav",
            actual: "/staging/Samples/Collected/b.wav")
        #expect(throws: expected) {
            try ALSFileRefSplicer.splice(xml: xml, edits: edits, rewrite: Self.crossAssigning)
        }
    }

    /// Why the obvious check is not enough, written down as a test: substituting the old values
    /// back into a cross-assigned file reconstructs the original byte for byte, so "it reverses
    /// cleanly" proves nothing. The per-site re-parse is the only check that sees the problem.
    @Test("Reverse substitution cannot see a cross-assigned edit; the re-parse can")
    func reverseSubstitutionIsBlindToASwap() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        let map = try ALSFileRefLocator.locate(xml: xml)
        let first = try #require(map.sites[0].path)
        let second = try #require(map.sites[1].path)

        let crossed = ALSFileRefSplicer.rewriteHighestOffsetFirst(xml, [
            .init(range: first.range, bytes: Data(second.value.utf8)),
            .init(range: second.range, bytes: Data(first.value.utf8)),
        ])
        #expect(crossed != xml)

        // The gate that does not work.
        let crossedMap = try ALSFileRefLocator.locate(xml: crossed)
        let restored = ALSFileRefSplicer.rewriteHighestOffsetFirst(crossed, [
            .init(range: try #require(crossedMap.sites[0].path).range, bytes: Data(first.value.utf8)),
            .init(range: try #require(crossedMap.sites[1].path).range, bytes: Data(second.value.utf8)),
        ])
        #expect(restored == xml, "the reverse substitution reconstructs the original either way")

        // The gate that does.
        #expect(throws: ALSFileRefSpliceError.self) {
            try ALSFileRefSplicer.splice(
                xml: xml,
                edits: [
                    ALSFileRefEdit(index: 0, path: second.value),
                    ALSFileRefEdit(index: 1, path: first.value),
                ],
                rewrite: Self.crossAssigning)
        }
    }

    @Test("A rewriter that quietly drops the edit is caught")
    func aDroppedEditIsCaught() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        let parsed = try ALSParser.parse(xml: xml)
        let original = try #require(parsed.sampleRefs[0].path)
        let doingNothing: ALSFileRefSplicer.Rewriter = { xml, _ in xml }

        let expected = ALSFileRefSpliceError.verificationFailed(
            index: 0, field: .path, expected: "/staging/a.wav", actual: original)
        #expect(throws: expected) {
            try ALSFileRefSplicer.splice(
                xml: xml,
                edits: [ALSFileRefEdit(index: 0, path: "/staging/a.wav")],
                rewrite: doingNothing)
        }
    }

    /// Collateral damage to a site nobody asked to change is caught by the same pass, because the
    /// gate checks every sample reference rather than only the edited ones.
    @Test("An edit that lands in a neighbouring site is caught")
    func collateralDamageIsCaught() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        let map = try ALSFileRefLocator.locate(xml: xml)
        let neighbour = try #require(map.sites[1].path).range
        let misdirected: ALSFileRefSplicer.Rewriter = { xml, replacements in
            let moved = replacements.map { ALSFileRefSplicer.Replacement(range: neighbour, bytes: $0.bytes) }
            return ALSFileRefSplicer.rewriteHighestOffsetFirst(xml, moved)
        }

        #expect(throws: ALSFileRefSpliceError.self) {
            try ALSFileRefSplicer.splice(
                xml: xml,
                edits: [ALSFileRefEdit(index: 0, path: "/staging/a.wav")],
                rewrite: misdirected)
        }
    }

    // MARK: - Escaping

    @Test("A value needing XML escaping round-trips")
    func escapedValuesRoundTrip() throws {
        let awkward = "/staging/Samples/Collected/Ben & Jerry <mix> \"take 2\" 'alt'\tfinal.wav"
        let document = makeSet(makeSampleRef(relativePath: "Samples/a.wav", path: "/project/a.wav"))

        let spliced = try ALSFileRefSplicer.splice(
            xml: document, edits: [ALSFileRefEdit(index: 0, path: awkward)])

        // The gate already asserted this, but the point of the test is the value, not the throw.
        #expect(try ALSParser.parse(xml: spliced).sampleRefs[0].path == awkward)

        let text = String(decoding: spliced, as: UTF8.self)
        #expect(text.contains("&amp;"))
        #expect(text.contains("&lt;mix&gt;"))
        #expect(text.contains("&quot;take 2&quot;"))
        // A tab would come back as a space if it were written literally.
        #expect(text.contains("&#x9;"))
        // An apostrophe needs no escaping inside a double-quoted attribute, and gets none.
        #expect(text.contains("'alt'"))
    }

    @Test("Escaping follows the quote the attribute actually uses")
    func escapingFollowsTheQuote() {
        #expect(ALSFileRefSplicer.escape(#"a "b" 'c'"#, quote: .double) == #"a &quot;b&quot; 'c'"#)
        #expect(ALSFileRefSplicer.escape(#"a "b" 'c'"#, quote: .single) == #"a "b" &apos;c&apos;"#)
    }

    @Test("A single-quoted attribute is rewritten in place, quote and all")
    func aSingleQuotedValueStaysSingleQuoted() throws {
        let document = makeSet("""
            \t\t<SampleRef>
            \t\t\t<FileRef>
            \t\t\t\t<Path Value='/project/a.wav' />
            \t\t\t</FileRef>
            \t\t</SampleRef>
            """)

        let spliced = try ALSFileRefSplicer.splice(
            xml: document, edits: [ALSFileRefEdit(index: 0, path: "/staging/it's here.wav")])

        let text = String(decoding: spliced, as: UTF8.self)
        #expect(text.contains("Value='/staging/it&apos;s here.wav'"))
        #expect(try ALSParser.parse(xml: spliced).sampleRefs[0].path == "/staging/it's here.wav")
    }

    // MARK: - Refusals

    @Test("An index that is not a sample reference is refused")
    func anUnknownSiteIsRefused() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        #expect(throws: ALSFileRefSpliceError.unknownSite(index: 12, siteCount: 12)) {
            try ALSFileRefSplicer.splice(xml: xml, edits: [ALSFileRefEdit(index: 12, path: "/x.wav")])
        }
    }

    @Test("Two edits for one site are refused rather than silently applied in order")
    func aDuplicateEditIsRefused() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        #expect(throws: ALSFileRefSpliceError.duplicateEdit(index: 2)) {
            try ALSFileRefSplicer.splice(xml: xml, edits: [
                ALSFileRefEdit(index: 2, path: "/a.wav"),
                ALSFileRefEdit(index: 2, path: "/b.wav"),
            ])
        }
    }

    /// Writing a missing element in would mean re-serialising the `FileRef`, which is the thing
    /// this code exists not to do.
    @Test("A field whose element is absent is refused, not invented")
    func anAbsentFieldIsRefused() throws {
        let document = makeSet("""
            \t\t<SampleRef>
            \t\t\t<FileRef>
            \t\t\t\t<RelativePathType Value="3" />
            \t\t\t\t<RelativePath Value="Samples/a.wav" />
            \t\t\t</FileRef>
            \t\t</SampleRef>
            """)

        #expect(throws: ALSFileRefSpliceError.fieldNotPresent(index: 0, field: .path)) {
            try ALSFileRefSplicer.splice(
                xml: document, edits: [ALSFileRefEdit(index: 0, path: "/staging/a.wav")])
        }
    }

    @Test("A set that does not parse is never rewritten")
    func anUnparsableSetIsRefused() {
        #expect(throws: ALSParseError.missingAbletonRoot) {
            try ALSFileRefSplicer.splice(xml: Data("<NotASet />".utf8), edits: [])
        }
    }

    // MARK: - Whole files

    @Test("Splicing a whole set keeps a gzipped file gzipped")
    func splicingAFileKeepsItsContainer() throws {
        let contents = try Data(contentsOf: ALSFixtures.currentSet)
        let xml = try ALSGunzip.decompressIfNeeded(contents)
        let edits = [
            ALSFileRefEdit(
                index: 0,
                relativePathType: 3,
                relativePath: "Samples/Collected/a.wav",
                path: "/staging/Samples/Collected/a.wav"),
        ]

        let rewritten = try ALSFileRefSplicer.spliceSetFile(contents: contents, edits: edits)

        #expect(ALSGunzip.isGzip(rewritten))
        #expect(try ALSGunzip.decompress(rewritten) == ALSFileRefSplicer.splice(xml: xml, edits: edits))
        #expect(try ALSParser.parse(fileContents: rewritten).sampleRefs[0].relativePath
            == "Samples/Collected/a.wav")
    }

    @Test("A plain-XML set comes back as plain XML")
    func aPlainSetStaysPlain() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        let rewritten = try ALSFileRefSplicer.spliceSetFile(contents: xml, edits: [])
        #expect(!ALSGunzip.isGzip(rewritten))
        #expect(rewritten == xml)
    }

    // MARK: - What collect will actually do (DESIGN.md §6.2)

    /// The seven `RelativePathType` 6 references in the fixture point at five User Library files,
    /// three of them at the same one. Collect copies those into the staging folder and repoints
    /// every reference at the copy; the five project-relative references are left alone.
    @Test("Repointing the library references resolves the whole set inside the staging folder")
    func collectingTheLibraryReferences() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        let before = try ALSParser.parse(xml: xml)
        let staging = URL(fileURLWithPath: "/staging/Triple Point - UKG Idea 2")

        var edits: [ALSFileRefEdit] = []
        var collected: Set<String> = []
        for (index, reference) in before.sampleRefs.enumerated()
        where reference.relativePathType == 6 {
            let relative = "Samples/Collected/\(try #require(reference.fileName))"
            let absolute = ALSSampleResolver.join(staging, relative)
            edits.append(ALSFileRefEdit(
                index: index, relativePathType: 3, relativePath: relative, path: absolute))
            collected.insert(absolute)
        }
        #expect(edits.count == 7)
        #expect(collected.count == 5)

        let spliced = try ALSFileRefSplicer.splice(xml: xml, edits: edits)
        let after = try ALSParser.parse(xml: spliced)

        // Only the paths moved: the set is otherwise the same document.
        #expect(after.tempo == before.tempo)
        #expect(after.tracks == before.tracks)
        #expect(after.plugins == before.plugins)

        let inProject = before.sampleRefs
            .filter { $0.relativePathType == 3 }
            .map { ALSSampleResolver.join(staging, $0.relativePath ?? "") }
        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(
                projectFolder: staging,
                userLibrary: URL(fileURLWithPath: "/user-library")),
            fileExistence: StubExistenceChecker(collected.union(inProject)))

        let resolution = resolver.resolve(after)
        #expect(resolution.missingCount == 0)
        #expect(resolution.samples(in: .inProject).count == resolution.uniqueCount)
    }
}
