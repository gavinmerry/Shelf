import Foundation
import Testing
@testable import ShelfCore

/// DESIGN.md 4.1, decided 2026-12-20: pack libraries are not projects.
///
/// Without this, the user's `Factory Packs` is one "project" wrapping 186 nested project folders
/// and 160,334 audio files, because the folder carries its own `Ableton Project Info/`.
@Suite("Pack libraries are not projects")
struct PackLibraryExclusionTests {

    @Test("A folder holding an Ableton Folder Info is pack content, with everything inside it")
    func abletonFolderInfoMarksAPack() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Packs/Ableton Folder Info/Factory Packs.cfg")
            try temp.makeFile("Packs/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Packs/Pack Demo.als")
            try temp.makeFile("Packs/Convolution Reverb/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Packs/Convolution Reverb/Lessons/Making an IR.als")
            try temp.makeFile("My Projects/Night Bus Home/Night Bus Home.als")

            #expect(try ProjectScanner().scan(roots: [temp.url]).map(\.name) == ["Night Bus Home"])
        }
    }

    @Test("Factory Packs is pack content by name, whatever it holds")
    func factoryPacksIsPackContentByName() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Factory Packs/Demo/Demo.als")
            try temp.makeFile("My Projects/Night Bus Home/Night Bus Home.als")

            #expect(try ProjectScanner().scan(roots: [temp.url]).map(\.name) == ["Night Bus Home"])
        }
    }

    @Test("Switching the exclusion off brings the pack content back")
    func packContentIsIncludedWhenAskedFor() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Packs/Ableton Folder Info/Factory Packs.cfg")
            try temp.makeFile("Packs/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Packs/Pack Demo.als")
            try temp.makeFile("Packs/Convolution Reverb/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Packs/Convolution Reverb/Lessons/Making an IR.als")

            var options = ProjectScanner.Options()
            options.excludesPackLibraries = false
            let projects = try ProjectScanner(options: options).scan(roots: [temp.url])

            #expect(Set(projects.map(\.name)) == ["Packs", "Convolution Reverb"])
            let pack = try #require(projects.first { $0.name == "Packs" })
            #expect(pack.sets.map(\.name) == ["Pack Demo"])
        }
    }

    @Test("A root that is itself pack content is skipped, so nesting cannot change the answer")
    func thePackRootItselfIsSkipped() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Packs/Ableton Folder Info/Factory Packs.cfg")
            try temp.makeFile("Packs/Pack Demo.als")
            let packs = temp.url.appendingPathComponent("Packs", isDirectory: true)

            #expect(try ProjectScanner().scan(roots: [packs]).isEmpty)
            // Same folder reached from one level up: the two must agree.
            #expect(try ProjectScanner().scan(roots: [temp.url]).isEmpty)
        }
    }

    @Test("A plain file called Ableton Folder Info does not make a folder a pack")
    func onlyAFolderCounts() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Night Bus Home/Ableton Folder Info", contents: "not a folder")
            try temp.makeFile("Night Bus Home/Night Bus Home.als")

            #expect(try ProjectScanner().scan(roots: [temp.url]).map(\.name) == ["Night Bus Home"])
        }
    }

    @Test("Ordinary project folders are not mistaken for packs")
    func ordinaryProjectsSurvive() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Night Bus Home/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Night Bus Home/Night Bus Home.als")

            #expect(ProjectLayout.isPackLibraryFolder(
                temp.url.appendingPathComponent("Night Bus Home", isDirectory: true)) == false)
            #expect(try ProjectScanner().scan(roots: [temp.url]).map(\.name) == ["Night Bus Home"])
        }
    }
}
