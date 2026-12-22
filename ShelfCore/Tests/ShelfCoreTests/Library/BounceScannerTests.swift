import Foundation
import Testing
@testable import ShelfCore

@Suite("Bounce discovery")
struct BounceScannerTests {
    @Test func fixtureHasNoBounces() throws {
        #expect(try BounceScanner.bounces(inProjectFolder: LibraryFixtures.triplePoint).isEmpty)
    }

    @Test func findsAudioFilesOutsideSamplesBackupAndProjectInfo() throws {
        try withLibraryTemporaryFolder { temp in
            let project = try temp.makeDirectory("Night Bus Home")
            try temp.makeFile("Night Bus Home/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Night Bus Home/Night Bus Home.als")
            try temp.makeFile("Night Bus Home/mix v4.wav", contents: "0123456789")
            try temp.makeFile("Night Bus Home/Bounces/mix v3.mp3")
            try temp.makeFile("Night Bus Home/Bounces/rough.AIFF")
            try temp.makeFile("Night Bus Home/notes.txt")
            try temp.makeFile("Night Bus Home/Samples/Imported/kick.wav")
            try temp.makeFile("Night Bus Home/Samples/Processed/Crop/loop.wav")
            try temp.makeFile("Night Bus Home/Backup/bounce-like.wav")
            try temp.makeFile("Night Bus Home/Ableton Project Info/preview.wav")
            try temp.makeFile("Night Bus Home/.hidden/secret.wav")

            let bounces = try BounceScanner.bounces(inProjectFolder: project)

            #expect(Set(bounces.map(\.fileName)) == ["mix v4.wav", "mix v3.mp3", "rough.AIFF"])
            let mix = try #require(bounces.first { $0.fileName == "mix v4.wav" })
            #expect(mix.size == 10)
            #expect(mix.modified > Date(timeIntervalSince1970: 0))
        }
    }

    @Test func leavesANestedProjectsBouncesToThatProject() throws {
        try withLibraryTemporaryFolder { temp in
            let outer = try temp.makeDirectory("Pack")
            try temp.makeFile("Pack/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Pack/demo.wav")
            try temp.makeFile("Pack/Kits/Kit Project/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Pack/Kits/Kit Project/kit demo.wav")

            let outerBounces = try BounceScanner.bounces(inProjectFolder: outer)
            #expect(outerBounces.map(\.fileName) == ["demo.wav"])

            let inner = outer
                .appendingPathComponent("Kits", isDirectory: true)
                .appendingPathComponent("Kit Project", isDirectory: true)
            #expect(try BounceScanner.bounces(inProjectFolder: inner).map(\.fileName) == ["kit demo.wav"])
        }
    }

    @Test func scannerCollectsBouncesWhenAsked() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Night Bus Home/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Night Bus Home/Night Bus Home.als")
            try temp.makeFile("Night Bus Home/mix v4.wav")
            try temp.makeFile("Night Bus Home/Samples/Imported/kick.wav")

            #expect(try ProjectScanner().scan(roots: [temp.url]).first?.bounces.isEmpty == true)

            var options = ProjectScanner.Options()
            options.discoversBounces = true
            let project = try #require(try ProjectScanner(options: options).scan(roots: [temp.url]).first)
            #expect(project.bounces.map(\.fileName) == ["mix v4.wav"])
        }
    }

    @Test func audioFilesOutsideAnyProjectAreNotBounces() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("loose.wav")
            try temp.makeFile("Night Bus Home/Night Bus Home.als")
            try temp.makeFile("Night Bus Home/mix.wav")

            var options = ProjectScanner.Options()
            options.discoversBounces = true
            let projects = try ProjectScanner(options: options).scan(roots: [temp.url])
            #expect(projects.count == 1)
            #expect(projects.first?.bounces.map(\.fileName) == ["mix.wav"])
        }
    }
}
