import Foundation
import Testing
@testable import ShelfCore

private struct StubSampleReferences: SetSampleReferenceProviding {
    let urlsBySetName: [String: [URL]]

    func referencedSampleURLs(forSetAt url: URL) throws -> [URL] {
        urlsBySetName[url.deletingPathExtension().lastPathComponent] ?? []
    }
}

@Suite("Unused files")
struct UnusedSampleFinderTests {
    @Test func findsTheFixturesStemSeparatedVocal() throws {
        let unused = try UnusedSampleFinder.unusedFiles(
            inProjectFolder: LibraryFixtures.triplePoint,
            referencedSamples: LibraryFixtures.referencedCropSampleURLs
        )

        #expect(unused.map(\.url.lastPathComponent) == [LibraryFixtures.unusedStemSampleName])
        #expect((unused.first?.size ?? 0) > 0)
    }

    @Test func neverReportsLivesAnalysisFiles() throws {
        let unused = try UnusedSampleFinder.unusedFiles(
            inProjectFolder: LibraryFixtures.triplePoint,
            referencedSamples: []
        )

        // Nothing referenced: every audio file under Samples/ is unused, but no `.asd` is listed.
        #expect(unused.count == 6)
        #expect(unused.allSatisfy { $0.url.pathExtension.lowercased() == "wav" })
    }

    @Test func pullsReferencesFromAProjectsSets() throws {
        let project = try #require(try ProjectScanner().scan(roots: [LibraryFixtures.fixturesRoot]).first)
        let provider = StubSampleReferences(
            urlsBySetName: ["Triple Point - UKG Idea 2": LibraryFixtures.referencedCropSampleURLs]
        )

        let unused = try UnusedSampleFinder.unusedFiles(in: project, using: provider)
        #expect(unused.map(\.url.lastPathComponent) == [LibraryFixtures.unusedStemSampleName])
    }

    @Test func backupsAreOnlyConsultedWhenAskedFor() throws {
        let project = try #require(try ProjectScanner().scan(roots: [LibraryFixtures.fixturesRoot]).first)
        let stem = LibraryFixtures.triplePoint
            .appendingPathComponent("Samples/Processed/Stems/\(LibraryFixtures.unusedStemSampleName)")
        let provider = StubSampleReferences(urlsBySetName: [
            "Triple Point - UKG Idea 2": LibraryFixtures.referencedCropSampleURLs,
            "post_ben_ufo [2026-10-26 210033]": [stem],
        ])

        #expect(try UnusedSampleFinder.unusedFiles(in: project, using: provider).count == 1)
        #expect(try UnusedSampleFinder.unusedFiles(
            in: project,
            using: provider,
            includingBackups: true
        ).isEmpty)
    }

    @Test func ignoresFilesOutsideSamples() throws {
        try withLibraryTemporaryFolder { temp in
            let project = try temp.makeDirectory("Project")
            try temp.makeFile("Project/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Project/mix.wav")
            try temp.makeFile("Project/Samples/Imported/used.wav")
            try temp.makeFile("Project/Samples/Imported/spare.wav")
            try temp.makeFile("Project/Samples/Imported/notes.txt")

            let used = project.appendingPathComponent("Samples/Imported/used.wav")
            let unused = try UnusedSampleFinder.unusedFiles(
                inProjectFolder: project,
                referencedSamples: [used]
            )
            #expect(unused.map(\.url.lastPathComponent) == ["spare.wav"])
        }
    }

    @Test func matchesReferencesThatCameThroughASymlinkedRoot() throws {
        try withLibraryTemporaryFolder { temp in
            let project = try temp.makeDirectory("Project")
            try temp.makeFile("Project/Samples/Imported/used.wav")
            try temp.makeFile("Project/Project.als")

            let link = temp.url.appendingPathComponent("link", isDirectory: true)
            try FileManager().createSymbolicLink(at: link, withDestinationURL: project)

            let viaLink = link.appendingPathComponent("Samples/Imported/used.wav")
            let unused = try UnusedSampleFinder.unusedFiles(
                inProjectFolder: project,
                referencedSamples: [viaLink]
            )
            #expect(unused.isEmpty)
        }
    }

    @Test func returnsNothingWhenThereIsNoSamplesFolder() throws {
        try withLibraryTemporaryFolder { temp in
            let project = try temp.makeDirectory("Project")
            try temp.makeFile("Project/Project.als")
            #expect(try UnusedSampleFinder.unusedFiles(
                inProjectFolder: project,
                referencedSamples: []
            ).isEmpty)
        }
    }
}
