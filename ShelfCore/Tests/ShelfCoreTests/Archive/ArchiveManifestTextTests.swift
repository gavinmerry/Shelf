import Foundation
import Testing
@testable import ShelfCore

@Suite("ARCHIVE.txt")
struct ArchiveManifestTextTests {
    private let london = TimeZone(identifier: "Europe/London")!
    /// 2026-12-23 00:49:31 UTC.
    private let archivedOn = Date(timeIntervalSince1970: 1_797_986_971)

    private func manifest(
        plugins: [ArchiveManifest.Plugin] = [],
        sets: [ArchiveManifest.SetVersion] = [],
        files: [ArchiveManifest.FileDigest] = [],
        notes: String = "A note.",
        tags: [String] = ["ukg"],
        rating: Int? = 4,
        liveVersion: String? = "12.4.17"
    ) -> ArchiveManifest {
        ArchiveManifest(
            projectName: "Night Bus Home",
            archivedOn: archivedOn,
            timeZone: london,
            liveVersion: liveVersion,
            sets: sets,
            plugins: plugins,
            notes: notes,
            tags: tags,
            rating: rating,
            sizes: .init(projectBytes: 100, librarySampleBytes: 200, coreLibraryBytes: 0),
            files: files)
    }

    /// DESIGN.md §6.3 lists exactly what has to be in here. The whole header is pinned, because
    /// this file is the thing a stranger reads on a different Mac in five years.
    @Test func theHeaderIsPinned() {
        let text = ArchiveManifestText.render(manifest())
        #expect(text.hasPrefix("""
            Shelf archive
            =============

            Project       Night Bus Home
            Archived      2026-12-23
            Zip           Night Bus Home (archived 2026-12-23).zip
            Live version  12.4.17
            Rating        4 of 5
            Tags          ukg

            Notes
              A note.
            """))
    }

    @Test func everythingTheSpecAsksForIsPresent() {
        let text = ArchiveManifestText.render(manifest(
            plugins: [.init(name: "Serum 2", format: .vst3, maker: "Xfer", version: "2.0.1")],
            sets: [.init(path: "Night Bus Home.als", liveVersion: "12.4.17")],
            files: [.init(path: "Night Bus Home.als", size: 1234, sha256: String(repeating: "a", count: 64))]))

        for required in ["Live version", "Serum 2", "Xfer", "2.0.1", "Notes", "ukg",
                         "Rating", "2026-12-23", "Size", "Sets", "Plugins", "Files"] {
            #expect(text.contains(required), "ARCHIVE.txt is missing \(required)")
        }
        #expect(text.contains(String(repeating: "a", count: 64)))
    }

    /// §6.3: "every plugin with its format, maker and version **where known**." A plugin Shelf
    /// could not identify must still be listed — it is exactly what the next Mac will be missing.
    @Test func aPluginWithNoMakerOrVersionIsStillListed() {
        let text = ArchiveManifestText.render(manifest(
            plugins: [.init(name: "Mystery Thing", format: .vst2, maker: nil, version: nil)]))

        #expect(text.contains("Mystery Thing"))
        #expect(text.contains(ArchiveManifestText.unknownMaker))
        #expect(text.contains(ArchiveManifestText.unknownVersion))
    }

    @Test func emptySectionsSaySoRatherThanBeingBlank() {
        let text = ArchiveManifestText.render(manifest(notes: "", tags: [], rating: nil))
        #expect(text.contains("Plugins (0)"))
        #expect(text.contains(ArchiveManifestText.phraseNone))
        #expect(!text.contains("Rating        4 of 5"))
    }

    @Test func anUnknownLiveVersionIsNamedNotLeftBlank() {
        let text = ArchiveManifestText.render(manifest(liveVersion: nil))
        #expect(text.contains(ArchiveManifestText.unknownLiveVersion))
    }

    /// The file it sits inside cannot carry its own checksum, and saying so beats leaving a
    /// reader to wonder why the list is one short.
    @Test func itExplainsWhyItIsNotInItsOwnFileList() {
        let text = ArchiveManifestText.render(manifest())
        #expect(text.contains(ArchiveManifestText.fileName))
        #expect(text.lowercased().contains("not listed"))
    }

    @Test func multiLineNotesAreIndentedUnderTheHeading() {
        let text = ArchiveManifestText.render(manifest(notes: "First line.\nSecond line."))
        #expect(text.contains("  First line."))
        #expect(text.contains("  Second line."))
    }

    @Test func theSizeBreakdownAddsUp() {
        let text = ArchiveManifestText.render(manifest())
        #expect(text.contains("Total            300 bytes"))
    }

    @Test func theFileNameIsTheOneTheSpecNames() {
        #expect(ArchiveManifestText.fileName == "ARCHIVE.txt")
    }
}

@Suite("The archive zip's name")
struct ArchiveZipNameTests {
    private let london = TimeZone(identifier: "Europe/London")!

    @Test func itIsTheNameTheSpecGives() {
        let name = ArchiveZipName.make(
            projectName: "Night Bus Home",
            archivedOn: Date(timeIntervalSince1970: 1_797_986_971),
            timeZone: london)
        #expect(name == "Night Bus Home (archived 2026-12-23).zip")
    }

    /// The date is the user's local day, not UTC's: a project archived at 23:00 in Auckland is
    /// archived on that day as far as the person doing it is concerned.
    @Test func theDayIsLocal() {
        let auckland = TimeZone(identifier: "Pacific/Auckland")!
        // 2026-12-23 11:30 UTC is 2026-12-24 00:30 in Auckland.
        let instant = Date(timeIntervalSince1970: 1_798_025_400)
        #expect(ArchiveDate.day(instant, timeZone: auckland) == "2026-12-24")
        #expect(ArchiveDate.day(instant, timeZone: TimeZone(identifier: "UTC")!) == "2026-12-23")
    }

    /// A project name is a folder name and can hold anything a file system allows; the zip's name
    /// must still be a legal file name.
    @Test func anAwkwardProjectNameStillMakesALegalFileName() {
        let name = ArchiveZipName.make(
            projectName: "Mix / Master: v2",
            archivedOn: Date(timeIntervalSince1970: 1_797_986_971),
            timeZone: london)
        #expect(!name.contains("/"))
        #expect(!name.contains(":"))
        #expect(name.hasSuffix(".zip"))
    }
}
