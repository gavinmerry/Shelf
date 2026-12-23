import Foundation
import Testing
@testable import ShelfCore

@Suite("Project discovery")
struct ProjectScannerTests {

    // MARK: - The real fixture

    @Test func findsTheFixtureProjectByTheFallbackRule() throws {
        let projects = try ProjectScanner().scan(roots: [LibraryFixtures.fixturesRoot])

        #expect(projects.count == 1)
        let project = try #require(projects.first)
        #expect(project.name == "Triple Point - UKG Idea 2")
        #expect(project.folder.lastPathComponent == "Triple Point - UKG Idea 2")
        // The fixture has no `Ableton Project Info/` (git cannot store an empty directory), so it
        // is the fallback half of DESIGN.md 4.1 that must recognise it.
        #expect(project.hasProjectInfoFolder == false)
    }

    @Test func separatesTheCurrentSetFromLivesBackups() throws {
        let project = try #require(try ProjectScanner().scan(roots: [LibraryFixtures.fixturesRoot]).first)

        #expect(project.sets.count == 1)
        #expect(project.currentSet?.name == "Triple Point - UKG Idea 2")
        #expect(project.currentSet?.url.deletingLastPathComponent().path == project.folder.path)
        #expect(project.backups.count == 4)
        #expect(project.backups.allSatisfy {
            $0.url.deletingLastPathComponent().lastPathComponent == "Backup"
        })
        #expect((project.currentSet?.size ?? 0) > 0)
    }

    @Test func groupsBackupsByFolderEvenThoughTheyCarryAnOldSetName() throws {
        let project = try #require(try ProjectScanner().scan(roots: [LibraryFixtures.fixturesRoot]).first)

        #expect(Set(project.backups.map(\.setName)) == ["post_ben_ufo"])
        #expect(project.currentSet?.name == "Triple Point - UKG Idea 2")
        #expect(project.backups.allSatisfy { $0.setName != project.currentSet?.name })
    }

    @Test func ordersBackupsByTheStampInTheirNameNotByModificationTime() throws {
        let project = try #require(try ProjectScanner().scan(roots: [LibraryFixtures.fixturesRoot]).first)

        #expect(project.backups.map { $0.stamp?.description } == [
            "2026-10-26 210033",
            "2026-12-18 130836",
            "2026-12-19 193732",
            "2026-12-19 193753",
        ])
        // A checkout writes the four files within milliseconds of each other, which is exactly why
        // the stamp, not the mtime, has to carry the save order.
        let times = project.backups.map(\.modified.timeIntervalSince1970)
        #expect((times.max() ?? 0) - (times.min() ?? 0) < 1)
    }

    @Test func backupOrderFollowsTheStampEvenWhenModificationTimesDisagree() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeDirectory("Project/Ableton Project Info")
            try temp.makeFile("Project/Project.als")
            try temp.makeFile(
                "Project/Backup/old name [2026-01-01 010101].als",
                modified: Date(timeIntervalSince1970: 9_000_000)
            )
            try temp.makeFile(
                "Project/Backup/new name [2026-02-02 020202].als",
                modified: Date(timeIntervalSince1970: 1_000_000)
            )

            let project = try #require(try ProjectScanner().scan(roots: [temp.url]).first)
            #expect(project.backups.map(\.setName) == ["old name", "new name"])
        }
    }

    @Test func ignoresTheUnknownDotFolderInTheFixture() throws {
        var options = ProjectScanner.Options()
        options.discoversBounces = true
        let projects = try ProjectScanner(options: options).scan(roots: [LibraryFixtures.fixturesRoot])

        let touched = projects.flatMap { project in
            [project.folder.path]
                + project.sets.map(\.url.path)
                + project.backups.map(\.url.path)
                + project.bounces.map(\.url.path)
        }
        #expect(touched.allSatisfy { !$0.contains(".MAKID") })
    }

    @Test func reportsProgressAndFinishes() throws {
        var options = ProjectScanner.Options()
        options.progressInterval = 1
        var updates: [ScanProgress] = []
        let projects = try ProjectScanner(options: options)
            .scan(roots: [LibraryFixtures.fixturesRoot]) { updates.append($0) }

        #expect(updates.count > 1)
        #expect(updates.dropLast().allSatisfy { !$0.isFinished })
        let final = try #require(updates.last)
        #expect(final.isFinished)
        #expect(final.projectsFound == projects.count)
        #expect(final.setFilesFound == 5)
        #expect(final.entriesVisited > 10)
    }

    @Test func stopsWhenTheSurroundingTaskIsCancelled() async throws {
        let root = LibraryFixtures.fixturesRoot
        let task = Task<[DiscoveredProject], Error> {
            while !Task.isCancelled { await Task.yield() }
            return try ProjectScanner().scan(roots: [root])
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    // MARK: - Temp trees

    @Test func prefersTheProjectInfoFolderOverTheFallback() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Night Bus Home/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Night Bus Home/Night Bus Home.als")
            try temp.makeFile("Night Bus Home/Templates/Idea.als")
            try temp.makeFile("Night Bus Home/Backup/Night Bus Home [2026-11-01 101010].als")

            let projects = try ProjectScanner().scan(roots: [temp.url])

            #expect(projects.count == 1)
            let project = try #require(projects.first)
            #expect(project.hasProjectInfoFolder)
            #expect(project.folder.lastPathComponent == "Night Bus Home")
            // A set in a subfolder still belongs to the project folder, not to its own folder.
            #expect(Set(project.sets.map(\.name)) == ["Night Bus Home", "Idea"])
            #expect(project.backups.count == 1)
        }
    }

    @Test func treatsANestedProjectFolderAsItsOwnProject() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Pack/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Pack/Pack Demo.als")
            try temp.makeFile("Pack/Kits/Kit Project/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Pack/Kits/Kit Project/Kit.als")

            let projects = try ProjectScanner().scan(roots: [temp.url])

            // Results come back sorted by path, so the outer folder precedes the nested one.
            #expect(projects.map(\.name) == ["Pack", "Kit Project"])
            let pack = try #require(projects.first { $0.name == "Pack" })
            let kit = try #require(projects.first { $0.name == "Kit Project" })
            #expect(pack.sets.map(\.name) == ["Pack Demo"])
            #expect(kit.sets.map(\.name) == ["Kit"])
        }
    }

    @Test func fallsBackToTheFolderAboveBackupWhenOnlyBackupsExist() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Lost Project/Backup/old name [2026-05-04 030201].als")

            let projects = try ProjectScanner().scan(roots: [temp.url])

            #expect(projects.count == 1)
            let project = try #require(projects.first)
            #expect(project.name == "Lost Project")
            #expect(project.sets.isEmpty)
            #expect(project.backups.count == 1)
            #expect(project.backups.first?.setName == "old name")
        }
    }

    @Test func currentSetIsTheMostRecentlyModifiedSet() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeDirectory("Idea Project/Ableton Project Info")
            try temp.makeFile("Idea Project/v1.als", modified: Date(timeIntervalSince1970: 1_000_000))
            try temp.makeFile("Idea Project/v3.als", modified: Date(timeIntervalSince1970: 3_000_000))
            try temp.makeFile("Idea Project/v2.als", modified: Date(timeIntervalSince1970: 2_000_000))

            let project = try #require(try ProjectScanner().scan(roots: [temp.url]).first)

            #expect(project.sets.map(\.name) == ["v3", "v2", "v1"])
            #expect(project.currentSet?.name == "v3")
            #expect(project.lastModified == Date(timeIntervalSince1970: 3_000_000))
        }
    }

    @Test func skipsHiddenFoldersAppBundlesAndSiblingRoots() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile(".MAKID/hidden.als")
            try temp.makeFile(".Trash/Old Project/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile(".Trash/Old Project/Old.als")
            try temp.makeFile("Some App.app/Contents/Resources/Template.als")
            try temp.makeFile("Real Project/Real.als")

            let projects = try ProjectScanner().scan(roots: [temp.url])

            #expect(projects.map(\.name) == ["Real Project"])
        }
    }

    /// Two Live packs in the user's library carry the Finder bundle bit, so macOS reports them as
    /// packages even though they are ordinary folders holding sets.
    @Test func descendsIntoFoldersMacOSReportsAsPackages() throws {
        try withLibraryTemporaryFolder { temp in
            var pack = try temp.makeDirectory("Convolution Reverb")
            try temp.makeFile("Convolution Reverb/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Convolution Reverb/Lessons/Sets/Making an IR.als")

            var values = URLResourceValues()
            values.isPackage = true
            try pack.setResourceValues(values)
            try #require(pack.resourceValues(forKeys: [.isPackageKey]).isPackage == true)

            let project = try #require(try ProjectScanner().scan(roots: [temp.url]).first)
            #expect(project.sets.map(\.name) == ["Making an IR"])
        }
    }

    @Test func emptyProjectFoldersAreExcludedUnlessAskedFor() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Empty Project/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Empty Project/Samples/Imported/kick.wav")
            try temp.makeFile("Full Project/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Full Project/Full.als")

            #expect(try ProjectScanner().scan(roots: [temp.url]).map(\.name) == ["Full Project"])

            var options = ProjectScanner.Options()
            options.includesEmptyProjects = true
            let all = try ProjectScanner(options: options).scan(roots: [temp.url])
            #expect(Set(all.map(\.name)) == ["Empty Project", "Full Project"])
        }
    }

    @Test func scansEveryInjectedRoot() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("A/Project One/One.als")
            try temp.makeFile("B/Project Two/Two.als")

            let roots = [
                temp.url.appendingPathComponent("A", isDirectory: true),
                temp.url.appendingPathComponent("B", isDirectory: true),
            ]
            let projects = try ProjectScanner().scan(roots: roots)
            #expect(Set(projects.map(\.name)) == ["Project One", "Project Two"])
        }
    }

    @Test func prunedDirectoryNamesAreNotDescendedInto() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Project/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Project/Project.als")
            try temp.makeFile("Project/Samples/Imported/stray.als")

            var options = ProjectScanner.Options()
            options.prunedDirectoryNames = [ProjectLayout.samplesFolderName]
            let project = try #require(try ProjectScanner(options: options).scan(roots: [temp.url]).first)
            #expect(project.sets.map(\.name) == ["Project"])
        }
    }

    /// `DestinationPolicy` refuses a destination inside a library folder, but a folder can become
    /// a library folder after a destination is already there. The store is pruned whatever the
    /// options say, so a scan never walks it and a snapshot never copies itself.
    @Test func aBackupStoreIsNeverDescendedIntoWhateverTheOptionsSay() throws {
        try withLibraryTemporaryFolder { temp in
            try temp.makeFile("Project/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("Project/Project.als")
            try temp.makeFile("\(DestinationLayout.storeFolderName)/objects/ab/restored.als")
            try temp.makeFile(
                "\(DestinationLayout.storeFolderName)/Old Project/Ableton Project Info/Project10_0_0.cfg")
            try temp.makeFile("\(DestinationLayout.storeFolderName)/Old Project/Old.als")

            let projects = try ProjectScanner().scan(roots: [temp.url])

            #expect(projects.map(\.name) == ["Project"])
            #expect(projects.flatMap { $0.sets.map(\.name) } == ["Project"])
        }
    }
}
