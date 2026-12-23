import Foundation
import Testing
@testable import ShelfCore

@Suite("Locating sample FileRef byte ranges")
struct ALSFileRefLocatorTests {
    // MARK: - Scratch documents

    /// A minimal set with an `<Ableton>` root, so the same document can be handed to `ALSParser`
    /// and the two passes compared on it.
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

    private func makeSampleRef(type: String = "3", relativePath: String, path: String) -> String {
        """
        \t\t<SampleRef Id="0">
        \t\t\t<FileRef>
        \t\t\t\t<RelativePathType Value="\(type)" />
        \t\t\t\t<RelativePath Value="\(relativePath)" />
        \t\t\t\t<Path Value="\(path)" />
        \t\t\t\t<Type Value="2" />
        \t\t\t\t<OriginalFileSize Value="48404" />
        \t\t\t\t<OriginalCrc Value="40953" />
        \t\t\t</FileRef>
        \t\t</SampleRef>
        """
    }

    private func decompressedXML(of setURL: URL) throws -> Data {
        try ALSGunzip.decompressIfNeeded(Data(contentsOf: setURL))
    }

    // MARK: - Agreement with ALSParser

    @Test(
        "Every fixture set locates exactly the sample refs ALSParser finds, in the same order",
        arguments: ALSFixtures.allSetsOldestFirst)
    func theTwoPassesAgree(setURL: URL) throws {
        let xml = try decompressedXML(of: setURL)
        let document = try ALSParser.parse(xml: xml)
        let map = try ALSFileRefLocator.locate(xml: xml)

        #expect(map.sites.count == document.sampleRefs.count)
        #expect(map.nonSampleFileRefCount == document.nonSampleFileRefCount)

        for (site, reference) in zip(map.sites, document.sampleRefs) {
            #expect(site.relativePathType.flatMap { Int($0.value) } == reference.relativePathType)
            #expect(site.relativePath?.value == reference.relativePath)
            #expect(site.path?.value == reference.path)
        }
    }

    @Test("The current set: 12 sample refs and 10 preset refs, as fixtures/README.md says")
    func theCurrentSetMatchesTheDocumentedCounts() throws {
        let map = try ALSFileRefLocator.locate(xml: try decompressedXML(of: ALSFixtures.currentSet))
        #expect(map.sites.count == 12)
        #expect(map.nonSampleFileRefCount == 10)
        #expect(map.sites.map(\.index) == Array(0..<12))
    }

    /// The whole point of the pass: the ranges have to name the value bytes and nothing else.
    @Test("Each range covers exactly the bytes between the attribute's quotes")
    func rangesStopAtTheQuotes() throws {
        let xml = try decompressedXML(of: ALSFixtures.currentSet)
        let bytes = [UInt8](xml)
        let map = try ALSFileRefLocator.locate(xml: xml)

        for site in map.sites {
            for field in ALSFileRefField.allCases {
                let value = try #require(site[field], "site \(site.index) has no \(field.elementName)")
                #expect(value.quote == .double)
                #expect(bytes[value.range.lowerBound - 1] == value.quote.rawValue)
                #expect(bytes[value.range.upperBound] == value.quote.rawValue)
                // No fixture value contains an entity reference, so the raw bytes are the value.
                #expect(String(decoding: bytes[value.range], as: UTF8.self) == value.value)
            }
        }
    }

    // MARK: - The sample rule (DESIGN.md §4.8)

    @Test("Only a FileRef whose parent is SampleRef is a site; a preset ref is not")
    func presetReferencesAreNotSites() throws {
        let document = makeSet("""
            \t\t<LastPresetRef>
            \t\t\t<Value>
            \t\t\t\t<FilePresetRef>
            \t\t\t\t\t<FileRef>
            \t\t\t\t\t\t<Path Value="/Users/nsh/Live 11 Core Library/preset.adv" />
            \t\t\t\t\t</FileRef>
            \t\t\t\t</FilePresetRef>
            \t\t\t</Value>
            \t\t</LastPresetRef>
            \(makeSampleRef(relativePath: "Samples/a.wav", path: "/project/Samples/a.wav"))
            """)

        let map = try ALSFileRefLocator.locate(xml: document)
        #expect(map.sites.count == 1)
        #expect(map.nonSampleFileRefCount == 1)
        // Index 0 is the sample, not the preset that came first in the document.
        #expect(map.sites[0].path?.value == "/project/Samples/a.wav")
        #expect(try ALSParser.parse(xml: document).nonSampleFileRefCount == 1)
    }

    @Test("A self-closing sample FileRef is an empty slot: a site with nothing to rewrite")
    func selfClosingFileRefIsAnEmptySite() throws {
        let document = makeSet("""
            \t\t<SampleRef Id="0">
            \t\t\t<FileRef />
            \t\t</SampleRef>
            \(makeSampleRef(relativePath: "Samples/a.wav", path: "/project/Samples/a.wav"))
            """)

        let map = try ALSFileRefLocator.locate(xml: document)
        #expect(map.sites.count == 2)
        #expect(map.sites[0].path == nil)
        #expect(map.sites[0].relativePath == nil)
        #expect(map.sites[0].relativePathType == nil)
        #expect(map.sites[1].path?.value == "/project/Samples/a.wav")
        // ALSParser counts the empty slot as a sample ref too, which is why it has to be a site.
        #expect(try ALSParser.parse(xml: document).sampleRefs.count == 2)
    }

    @Test("Fields deeper than a FileRef's direct children are ignored")
    func onlyDirectChildrenCount() throws {
        let document = makeSet("""
            \t\t<SampleRef>
            \t\t\t<FileRef>
            \t\t\t\t<RelativePathType Value="3" />
            \t\t\t\t<SearchHint>
            \t\t\t\t\t<PathHint>
            \t\t\t\t\t\t<Path Value="/not/the/sample.wav" />
            \t\t\t\t\t</PathHint>
            \t\t\t\t</SearchHint>
            \t\t\t</FileRef>
            \t\t</SampleRef>
            """)

        let map = try ALSFileRefLocator.locate(xml: document)
        #expect(map.sites.count == 1)
        #expect(map.sites[0].path == nil)
        #expect(try ALSParser.parse(xml: document).sampleRefs[0].path == nil)
    }

    // MARK: - Reading attribute values

    /// A scan to the next `>` would end the tag in the middle of the path.
    @Test("An attribute value may contain a greater-than sign")
    func greaterThanInsideAValue() throws {
        let document = makeSet(makeSampleRef(
            relativePath: "Samples/a>b.wav", path: "/project/Samples/a>b.wav"))

        let map = try ALSFileRefLocator.locate(xml: document)
        #expect(map.sites.count == 1)
        #expect(map.sites[0].relativePath?.value == "Samples/a>b.wav")
        #expect(try ALSParser.parse(xml: document).sampleRefs[0].relativePath == "Samples/a>b.wav")
    }

    @Test("Entity and character references resolve to the same text ALSParser reports")
    func referencesResolve() throws {
        let escaped = "Samples/A &amp; B &lt;x&gt; &quot;q&quot; &apos;z&apos; &#65;&#x42;.wav"
        let document = makeSet(makeSampleRef(relativePath: escaped, path: "/project/x.wav"))

        let map = try ALSFileRefLocator.locate(xml: document)
        let located = try #require(map.sites[0].relativePath).value
        #expect(located == #"Samples/A & B <x> "q" 'z' AB.wav"#)
        #expect(try ALSParser.parse(xml: document).sampleRefs[0].relativePath == located)
    }

    /// Byte offsets, not line and column numbers: `XMLParser` counts characters, so one accented
    /// letter earlier in the file would put every subsequent column one byte out.
    @Test("A multi-byte character does not shift the ranges")
    func multiByteCharactersKeepTheRangesHonest() throws {
        let relative = "Samples/Café/kalimbá.wav"
        let document = makeSet(makeSampleRef(relativePath: relative, path: "/project/\(relative)"))

        let map = try ALSFileRefLocator.locate(xml: document)
        let value = try #require(map.sites[0].relativePath)
        let bytes = [UInt8](document)
        #expect(String(decoding: bytes[value.range], as: UTF8.self) == relative)
        #expect(value.range.count == relative.utf8.count)
        #expect(try ALSParser.parse(xml: document).sampleRefs[0].relativePath == relative)
    }

    @Test("A single-quoted attribute keeps its quote")
    func singleQuotedValues() throws {
        let document = makeSet("""
            \t\t<SampleRef>
            \t\t\t<FileRef>
            \t\t\t\t<Path Value='/project/Samples/a.wav' />
            \t\t\t</FileRef>
            \t\t</SampleRef>
            """)

        let map = try ALSFileRefLocator.locate(xml: document)
        let value = try #require(map.sites[0].path)
        #expect(value.quote == .single)
        #expect(value.value == "/project/Samples/a.wav")
    }

    @Test("A field written twice reads as the last one, which is what ALSParser does")
    func theLastFieldWins() throws {
        let document = makeSet("""
            \t\t<SampleRef>
            \t\t\t<FileRef>
            \t\t\t\t<Path Value="/first.wav" />
            \t\t\t\t<Path Value="/second.wav" />
            \t\t\t</FileRef>
            \t\t</SampleRef>
            """)

        let map = try ALSFileRefLocator.locate(xml: document)
        #expect(map.sites[0].path?.value == "/second.wav")
        #expect(try ALSParser.parse(xml: document).sampleRefs[0].path == "/second.wav")
    }

    @Test("A field element with no Value attribute leaves nothing to rewrite")
    func aFieldWithoutAValueAttribute() throws {
        let document = makeSet("""
            \t\t<SampleRef>
            \t\t\t<FileRef>
            \t\t\t\t<Path />
            \t\t\t</FileRef>
            \t\t</SampleRef>
            """)

        let map = try ALSFileRefLocator.locate(xml: document)
        #expect(map.sites.count == 1)
        #expect(map.sites[0].path == nil)
    }

    // MARK: - Things that are skipped

    @Test("Comments and CDATA are skipped whole, tags inside them included")
    func commentsAndCDATAAreSkipped() throws {
        let document = makeSet("""
            \t\t<!-- <SampleRef><FileRef><Path Value="/commented.wav" /></FileRef></SampleRef> -->
            \t\t<Note><![CDATA[<FileRef><Path Value="/cdata.wav" /></FileRef>]]></Note>
            \(makeSampleRef(relativePath: "Samples/a.wav", path: "/project/Samples/a.wav"))
            """)

        let map = try ALSFileRefLocator.locate(xml: document)
        #expect(map.sites.count == 1)
        #expect(map.nonSampleFileRefCount == 0)
        #expect(map.sites[0].path?.value == "/project/Samples/a.wav")
    }

    @Test("The XML declaration is not mistaken for an element")
    func theDeclarationIsSkipped() throws {
        let map = try ALSFileRefLocator.locate(
            xml: makeSet(makeSampleRef(relativePath: "a.wav", path: "/a.wav")))
        #expect(map.sites.count == 1)
    }

    // MARK: - Strictness

    /// A DOCTYPE can carry quoted strings and nested declarations. Skipping it by eye could
    /// swallow a FileRef and shift every index after it, so it is refused instead.
    @Test("A DOCTYPE is refused rather than guessed at")
    func aDoctypeIsRefused() throws {
        let document = Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE Ableton SYSTEM "ableton.dtd">
            <Ableton><LiveSet /></Ableton>
            """.utf8)

        #expect(throws: ALSFileRefScanError.self) {
            try ALSFileRefLocator.locate(xml: document)
        }
    }

    @Test("A mismatched end tag throws rather than silently re-parenting the next FileRef")
    func aMismatchedEndTagThrows() throws {
        let document = Data("<Ableton><LiveSet><SampleRef></LiveSet></SampleRef></Ableton>".utf8)
        #expect(throws: ALSFileRefScanError.self) {
            try ALSFileRefLocator.locate(xml: document)
        }
    }

    @Test("A document that ends inside an element throws")
    func anUnterminatedElementThrows() throws {
        #expect(throws: ALSFileRefScanError.unterminatedElement(name: "SampleRef")) {
            try ALSFileRefLocator.locate(xml: Data("<Ableton><SampleRef>".utf8))
        }
    }

    @Test("An unterminated tag throws")
    func anUnterminatedTagThrows() throws {
        #expect(throws: ALSFileRefScanError.self) {
            try ALSFileRefLocator.locate(xml: Data(#"<Ableton><Path Value="unclosed"#.utf8))
        }
    }

    @Test("An unquoted attribute value throws")
    func anUnquotedValueThrows() throws {
        #expect(throws: ALSFileRefScanError.self) {
            try ALSFileRefLocator.locate(xml: Data("<Ableton><Path Value=3 /></Ableton>".utf8))
        }
    }

    @Test("An unknown entity reference in a located value throws")
    func anUnknownEntityThrows() throws {
        let document = makeSet("""
            \t\t<SampleRef>
            \t\t\t<FileRef>
            \t\t\t\t<Path Value="/&mystery;.wav" />
            \t\t\t</FileRef>
            \t\t</SampleRef>
            """)

        #expect(throws: ALSFileRefScanError.self) {
            try ALSFileRefLocator.locate(xml: document)
        }
    }

    @Test("An empty document has no sites")
    func anEmptyDocument() throws {
        let map = try ALSFileRefLocator.locate(xml: Data())
        #expect(map.sites.isEmpty)
        #expect(map.nonSampleFileRefCount == 0)
    }
}
