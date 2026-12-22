import Foundation
import Testing
@testable import ShelfCore

@Suite("Sample references over the parser")
struct ALSSampleReferenceProviderTests {

    private func provider(
        projectFolder: URL? = nil,
        userLibrary: URL? = nil,
        roots: [URL]
    ) -> ALSSampleReferenceProvider {
        ALSSampleReferenceProvider(
            projectFolder: projectFolder,
            userLibraryRoot: userLibrary,
            packRoots: [],
            fileExistence: RootScopedExistenceChecker(roots))
    }

    @Test("Only the samples that resolved come back, and they are the five Crop files")
    func returnsResolvedSamplesOnly() throws {
        let fixture = LibraryFixtures.triplePoint
        let urls = try provider(roots: [fixture])
            .referencedSampleURLs(forSetAt: ALSFixtures.currentSet)

        #expect(urls.count == 5)
        #expect(Set(urls.map(\.lastPathComponent)) == Set(LibraryFixtures.referencedCropSampleNames))
        #expect(urls.allSatisfy { $0.path.hasPrefix(fixture.path) })
        #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test("The full resolution keeps the missing samples Shelf warns about")
    func exposesTheWholeResolution() throws {
        let resolution = try provider(roots: [LibraryFixtures.triplePoint])
            .resolution(forSetAt: ALSFixtures.currentSet)

        #expect(resolution.referenceCount == 12)
        #expect(resolution.uniqueCount == 10)
        #expect(resolution.missingCount == 5)
        #expect(resolution.samples(in: .inProject).count == 5)
        #expect(resolution.missing.allSatisfy { $0.reference.relativePathType == 6 })
    }

    @Test("The project folder is worked out from the set's path when it is not supplied")
    func derivesTheProjectFolder() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeDirectory("Night Bus Home/Ableton Project Info")
            let top = try temp.makeFile("Night Bus Home/Night Bus Home.als")
            let nested = try temp.makeFile("Night Bus Home/Templates/Idea.als")
            let backup = try temp.makeFile("Night Bus Home/Backup/old [2026-01-01 010101].als")
            let project = temp.url.appendingPathComponent("Night Bus Home", isDirectory: true)

            for set in [top, nested, backup] {
                #expect(
                    ProjectLayout.projectFolder(forSetAt: set).path == project.path,
                    "\(set.lastPathComponent)")
            }
        }
    }

    @Test("Without an Ableton Project Info the set's own folder is the project, never Backup/")
    func fallsBackToTheFolderAboveBackup() throws {
        try withLibraryTemporaryFolder { temp in
            let loose = try temp.makeFile("Lost Project/Lost.als")
            let backup = try temp.makeFile("Lost Project/Backup/old [2026-01-01 010101].als")
            let project = temp.url.appendingPathComponent("Lost Project", isDirectory: true)

            #expect(ProjectLayout.projectFolder(forSetAt: loose).path == project.path)
            #expect(ProjectLayout.projectFolder(forSetAt: backup).path == project.path)
        }
    }

    @Test("A backup set resolves its in-project samples through the project folder")
    func resolvesABackupAgainstTheProjectFolder() throws {
        let fixture = LibraryFixtures.triplePoint
        // The fixture has no `Ableton Project Info/` (git cannot store an empty directory), so
        // this exercises the fallback: the folder above `Backup/`.
        let newest = ALSFixtures.backup(ALSFixtures.backupNames[3])
        #expect(ProjectLayout.projectFolder(forSetAt: newest).path == fixture.path)

        let resolution = try provider(roots: [fixture]).resolution(forSetAt: newest)
        #expect(resolution.samples(in: .inProject).count == 5)
    }

    @Test("An injected User Library root turns missing samples into library samples")
    func resolvesThroughTheUserLibrary() throws {
        let userLibrary = try makeTemporaryDirectory("user-library")
        defer { try? FileManager.default.removeItem(at: userLibrary) }

        let document = try ALSParser.parse(fileURL: ALSFixtures.currentSet)
        for reference in document.sampleRefs where reference.relativePathType == 6 {
            guard let relativePath = reference.relativePath else { continue }
            let url = userLibrary.appendingPathComponent(relativePath)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }

        let resolution = try provider(userLibrary: userLibrary, roots: [LibraryFixtures.triplePoint, userLibrary])
            .resolution(forSetAt: ALSFixtures.currentSet)

        #expect(resolution.missingCount == 0)
        #expect(resolution.samples(in: .library).count == 5)
        #expect(resolution.samples(in: .inProject).count == 5)
    }

    @Test("UnusedSampleFinder finds the stem the current set does not reference")
    func feedsTheUnusedSampleFinder() throws {
        let project = DiscoveredProject(
            folder: LibraryFixtures.triplePoint,
            hasProjectInfoFolder: false,
            sets: [DiscoveredSet(file: DiscoveredFile(
                url: ALSFixtures.currentSet,
                size: 0,
                modified: .distantPast))],
            backups: [],
            bounces: [])

        let unused = try UnusedSampleFinder.unusedFiles(
            in: project,
            using: provider(roots: [LibraryFixtures.triplePoint]))

        #expect(unused.map(\.url.lastPathComponent) == [LibraryFixtures.unusedStemSampleName])
    }

    @Test("A set that cannot be read throws rather than reporting no samples")
    func unreadableSetsThrow() throws {
        let temp = try makeTemporaryDirectory("corrupt")
        defer { try? FileManager.default.removeItem(at: temp) }
        let set = temp.appendingPathComponent("Broken.als")
        try Data("not gzip".utf8).write(to: set)

        #expect(throws: ALSParseError.self) {
            _ = try provider(roots: [temp]).referencedSampleURLs(forSetAt: set)
        }
    }
}
