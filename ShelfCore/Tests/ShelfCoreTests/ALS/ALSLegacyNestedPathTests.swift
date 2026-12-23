import Foundation
import Testing

@testable import ShelfCore

/// Telling "this set is from an older Live" apart from "this field is missing" (GitHub #41).
///
/// `ALSFileRefSplicer` rewrites a sample `FileRef` by overwriting the bytes of an existing
/// `Value` attribute, and deliberately never writes an element in: inventing one means
/// re-serialising the `FileRef`, which is exactly what "keep every other byte identical"
/// (CLAUDE.md, DESIGN.md §6.2) rules out. So a set using Live 10/11's nested `PathElement` form
/// cannot be collected, and being refused is strictly better than being mis-rewritten.
///
/// What was wrong was the *wording*: the refusal arrived from deep inside the splice as
/// "RelativePath is not present", after the project had already been copied into staging. The
/// locator now records that the element was there but carried no value, which is what makes the
/// two cases distinguishable at all.
///
/// **No Live 10/11 fixture is needed to test this.** The nested form is a documented shape
/// (`docs/als-format-findings.md`), so a set written in it is synthesised here. A real older set
/// is still wanted for the parser's sake — that is #12, and this suite does not stand in for it.
@Suite("Legacy nested FileRef paths")
struct ALSLegacyNestedPathTests {
    /// A set whose sample `FileRef` uses the nested form: `RelativePath` holds `PathElement`
    /// children rather than a `Value` attribute.
    static func setWithNestedRelativePath() -> Data {
        Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Ableton MajorVersion="5" MinorVersion="10.0_377" Creator="Ableton Live 10.1.42">
              <LiveSet>
                <Tracks>
                  <AudioTrack Id="8">
                    <SampleRef>
                      <FileRef>
                        <RelativePathType Value="3" />
                        <RelativePath>
                          <PathElement Dir="Samples" />
                          <PathElement Dir="Imported" />
                        </RelativePath>
                        <Name Value="kick.wav" />
                      </FileRef>
                    </SampleRef>
                  </AudioTrack>
                </Tracks>
              </LiveSet>
            </Ableton>
            """.utf8)
    }

    /// The same shape, but with `RelativePath` simply absent — a different problem that must not
    /// be excused as "an older Live".
    static func setWithNoRelativePathAtAll() -> Data {
        Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Ableton MajorVersion="5" MinorVersion="12.0_12049" Creator="Ableton Live 12.4.17">
              <LiveSet>
                <Tracks>
                  <AudioTrack Id="8">
                    <SampleRef>
                      <FileRef>
                        <RelativePathType Value="3" />
                        <Name Value="kick.wav" />
                      </FileRef>
                    </SampleRef>
                  </AudioTrack>
                </Tracks>
              </LiveSet>
            </Ableton>
            """.utf8)
    }

    @Test("A nested RelativePath is recorded as present-but-valueless, not as absent")
    func theNestedFormIsRecordedRatherThanIgnored() throws {
        let map = try ALSFileRefLocator.locate(xml: Self.setWithNestedRelativePath())

        let site = try #require(map.sites.first)
        #expect(map.sites.count == 1)
        // No range to splice, because there is no attribute…
        #expect(site.relativePath == nil)
        // …but the element was there, which is the distinction that matters.
        #expect(site.valuelessFields.contains(.relativePath))
        #expect(site.usesLegacyNestedPath)
        #expect(map.legacyNestedPathSiteIndices == [0])

        // The flat field alongside it is still read normally.
        #expect(site.relativePathType?.value == "3")
    }

    @Test("A genuinely absent field is not mistaken for the legacy form")
    func anAbsentFieldIsNotTheLegacyForm() throws {
        let map = try ALSFileRefLocator.locate(xml: Self.setWithNoRelativePathAtAll())

        let site = try #require(map.sites.first)
        #expect(site.relativePath == nil)
        #expect(site.valuelessFields.isEmpty)
        #expect(site.usesLegacyNestedPath == false)
        #expect(map.legacyNestedPathSiteIndices.isEmpty)
    }

    /// A `RelativePathType` with no value is not an older Live — it is a set Shelf does not
    /// understand, and saying the wrong thing about it would send the user down the wrong path.
    @Test("A valueless RelativePathType is not called an older Live")
    func aValuelessTypeIsNotTheLegacyForm() throws {
        let xml = Data("""
            <Ableton Creator="Ableton Live 12.4.17"><LiveSet><SampleRef><FileRef>
            <RelativePathType /><RelativePath Value="Samples/Imported" />
            </FileRef></SampleRef></LiveSet></Ableton>
            """.utf8)
        let map = try ALSFileRefLocator.locate(xml: xml)

        let site = try #require(map.sites.first)
        #expect(site.valuelessFields == [.relativePathType])
        #expect(
            site.usesLegacyNestedPath == false,
            "Only RelativePath and Path ever took the nested form")
    }

    @Test("Every fixture set is flat, so nothing here changes for Live 12")
    func theFixtureSetsAreAllFlat() throws {
        for url in ALSFixtures.allSetsOldestFirst {
            let xml = try ALSGunzip.decompress(Data(contentsOf: url))
            let map = try ALSFileRefLocator.locate(xml: xml)
            #expect(
                map.legacyNestedPathSiteIndices.isEmpty,
                "\(url.lastPathComponent) should use flat attributes")
            for site in map.sites {
                #expect(
                    site.valuelessFields.isEmpty,
                    "\(url.lastPathComponent) site \(site.index) has a valueless field")
            }
        }
    }

    @Test("The refusal explains the situation rather than naming a field")
    func theErrorSaysWhatToDoInstead() {
        let error = ArchiveCollectError.setSavedByAnOlderLive(
            set: "Old Idea.als", referenceCount: 3)
        let message = error.description

        #expect(message.contains("Old Idea.als"))
        #expect(message.contains("older version of Live"))
        #expect(message.contains("Collect All and Save"))
        #expect(message.contains("3 references"))
        // The thing the issue complained about: a field name instead of an explanation.
        #expect(message.contains("RelativePath") == false)

        let one = ArchiveCollectError.setSavedByAnOlderLive(set: "x.als", referenceCount: 1)
        #expect(one.description.contains("1 reference"))
        #expect(one.description.contains("1 references") == false)
    }
}
