import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

@Suite("Library indexer")
struct LibraryIndexerTests {

    // MARK: - Helpers

    /// Reports a file as present only when it really exists *and* sits inside the throwaway
    /// library. Without this, the fixture's absolute `Path` values resolve on the developer's Mac
    /// and the five missing samples vanish (fixtures/README.md).
    private static func existenceChecker(_ library: IndexerTestLibrary) -> RootScopedExistenceChecker {
        RootScopedExistenceChecker([library.root, library.root.resolvingSymlinksInPath()])
    }

    private static func indexer(
        _ library: IndexerTestLibrary,
        _ database: ShelfDatabase,
        configure: (inout LibraryIndexer.Options) -> Void = { _ in }
    ) -> LibraryIndexer {
        var options = LibraryIndexer.Options()
        options.userLibraryRoot = library.userLibrary
        options.packRoots = []
        configure(&options)
        return LibraryIndexer(
            database: database,
            options: options,
            fileExistence: existenceChecker(library))
    }

    /// The `RelativePathType` 6 paths the fixture's current set refers to, read from the set
    /// itself rather than hardcoded.
    private static func userLibraryRelativePaths() throws -> [String] {
        let document = try ALSParser.parse(fileURL: ALSFixtures.currentSet)
        var paths: [String] = []
        for reference in document.sampleRefs where reference.relativePathType == 6 {
            guard let path = reference.relativePath, !paths.contains(path) else { continue }
            paths.append(path)
        }
        return paths
    }

    // MARK: - A whole library

    @Test("A cold run indexes every project, parses every set and writes what the UI reads")
    func indexesAWholeLibrary() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home")
            try library.addFixtureProject(named: "Dusty Garage", keepingBackups: false)

            let recorder = ProgressRecorder()
            let summary = try await Self.indexer(library, database)
                .refresh(roots: [library.root], progress: recorder.callback)

            #expect(summary.projectsIndexed == 2)
            // Five sets in the project that kept Live's four auto-backups, one in the other.
            #expect(summary.setsParsed == 6)
            #expect(summary.setsFromCache == 0)
            #expect(summary.failures.isEmpty)
            #expect(summary.duration > 0)

            let summaries = try await database.library.projectSummaries()
            #expect(Set(summaries.map(\.project.displayName)) == ["Night Bus Home", "Dusty Garage"])
            let nightBus = try #require(summaries.first { $0.project.displayName == "Night Bus Home" })
            #expect(nightBus.setCount == 5)
            #expect(nightBus.pluginCount == 4)
            #expect(nightBus.missingSampleCount == 5)
            #expect(nightBus.bounceCount == 0)

            let projectID = try #require(nightBus.project.id)
            let current = try #require(try await database.library.currentSet(projectID: projectID))
            #expect(current.path.hasSuffix("Night Bus Home.als"))
            #expect(current.isBackup == false)
            #expect(current.liveVersion == "Ableton Live 12.4.17")
            #expect(current.tempo == 139.5)
            #expect(current.timeSig == "4/4")
            #expect(current.keyRoot == 0)
            #expect(current.keyScale == 0)
            #expect(current.inKey)
            #expect(current.trackCount == 9)
            #expect(current.sceneCount == 8)
            #expect(current.arrangementEndBeats == 112)
            #expect(current.size > 0)
            #expect(current.mtime > 0)

            let sets = try await database.library.sets(projectID: projectID)
            #expect(sets.filter(\.isBackup).count == 4)

            let plugins = try await database.library.pluginUses(setID: current.id!)
            #expect(plugins.map(\.name) == ["EchoBoy", "FASTERMASTER", "Phase Plant", "Pro-Q 3"])
            #expect(plugins.first { $0.name == "Pro-Q 3" }?.format == .audioUnit)
            #expect(plugins.first { $0.name == "Pro-Q 3" }?.maker == "FabFilter")
            #expect(plugins.first { $0.name == "Pro-Q 3" }?.uidOrCodes == "aumf:FQ3p:FabF")
            #expect(plugins.first { $0.name == "Pro-Q 3" }?.trackNames == ["DRUMS"])

            #expect(recorder.phases() == [.scanning, .parsing, .saving, .finished])
            let last = try #require(recorder.reports.last)
            #expect(last.phase == .finished)
            #expect(last.setsParsed == 6)
            #expect(last.setsTotal == 6)
            #expect(last.fractionComplete == 1)
            #expect(recorder.reports.filter { $0.phase == .parsing }.count == 6)
        }
    }

    @Test("The parsed extras the UI needs are stored, including the session-idea counts")
    func storesTheParsedExtras() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            try await Self.indexer(library, database).refresh(roots: [library.root])

            let projectID = try #require(try await database.library.projects().first?.id)
            let current = try #require(try await database.library.currentSet(projectID: projectID))
            let details = try #require(current.parsedDetails)

            #expect(details.sessionClipCount == 7)
            #expect(details.arrangementClipCount == 3)
            #expect(details.grooveClipCount == 1)
            #expect(details.uniqueSampleCount == 10)
            #expect(details.sampleRefCount == 12)
            #expect(details.missingSampleCount == 5)
            #expect(details.audioTrackCount == 5)
            #expect(details.midiTrackCount == 2)
            #expect(details.returnTrackCount == 2)
            #expect(details.keyName == "C Major")
            #expect(details.trackNames.first == "DRUMS")
            // fixtures/README.md: 7 session clips against 3 arrangement clips with 8 scenes.
            #expect(current.isSessionIdea)
        }
    }

    // MARK: - Samples

    @Test("Missing samples need both an injected User Library root and an injected existence probe")
    func findsMissingSamples() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)

            let summary = try await Self.indexer(library, database).refresh(roots: [library.root])
            #expect(summary.projectsWithMissingSamples == 1)
            #expect(summary.missingSampleCount == 5)

            let projectID = try #require(try await database.library.projects().first?.id)
            let current = try #require(try await database.library.currentSet(projectID: projectID))
            let counts = try await database.library.sampleCounts(setID: current.id!)
            #expect(counts[.inProject] == 5)
            #expect(counts[.missing] == 5)
            #expect(counts[.library] == nil)

            let missing = try await database.library.missingSamples(projectID: projectID)
            #expect(missing.count == 5)
            #expect(missing.allSatisfy { $0.relativePathType == 6 })
            #expect(missing.allSatisfy { $0.resolvedPath == nil })
            #expect(missing.allSatisfy { ($0.relativePath ?? "").hasPrefix("Samples/Splice/") })

            // The five that resolved did so through the project folder, not through the absolute
            // path the set recorded on the machine it was saved on.
            let inProject = try await database.library.samples(setID: current.id!)
                .filter { $0.status == .inProject }
            #expect(inProject.allSatisfy { ($0.resolvedPath ?? "").hasPrefix(library.root.path) })
            #expect(inProject.allSatisfy { ($0.path ?? "").hasPrefix(library.root.path) == false })
        }
    }

    @Test("Samples found under the injected User Library root are library, not missing")
    func resolvesAgainstTheInjectedUserLibrary() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            for relativePath in try Self.userLibraryRelativePaths() {
                try library.addUserLibrarySample(relativePath: relativePath)
            }

            let summary = try await Self.indexer(library, database).refresh(roots: [library.root])
            #expect(summary.missingSampleCount == 0)
            #expect(summary.projectsWithMissingSamples == 0)

            let projectID = try #require(try await database.library.projects().first?.id)
            let current = try #require(try await database.library.currentSet(projectID: projectID))
            let counts = try await database.library.sampleCounts(setID: current.id!)
            #expect(counts[.library] == 5)
            #expect(counts[.inProject] == 5)
            #expect(counts[.missing] == nil)
        }
    }

    // MARK: - Robustness

    @Test("A corrupt set is reported and everything else still indexes")
    func oneBadSetDoesNotStopTheRun() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            try library.addCorruptProject(named: "Broken Project")
            let truncated = try library.addTruncatedSet(inProjectNamed: "Truncated Project")

            let summary = try await Self.indexer(library, database).refresh(roots: [library.root])

            #expect(summary.projectsIndexed == 3)
            #expect(summary.setsParsed == 3)
            #expect(summary.failures.count == 2)
            #expect(summary.failures.contains { $0.path.hasSuffix("Broken Project.als") })
            #expect(summary.failures.contains { $0.path == truncated.path })
            #expect(summary.failures.allSatisfy { !$0.reason.isEmpty })

            // The good project is complete despite its neighbours.
            let good = try #require(try await database.library.project(
                folderPath: PathKey.make(library.project("Night Bus Home"))))
            let current = try #require(try await database.library.currentSet(projectID: good.id!))
            #expect(current.tempo == 139.5)
            #expect(try await database.library.samples(setID: current.id!).count == 10)

            // The unreadable sets are still listed, with nothing parsed out of them.
            let broken = try #require(try await database.library.project(
                folderPath: PathKey.make(library.project("Broken Project"))))
            let brokenSets = try await database.library.sets(projectID: broken.id!)
            #expect(brokenSets.count == 1)
            #expect(brokenSets.first?.trackCount == nil)
            #expect(brokenSets.first?.tempo == nil)
        }
    }

    @Test("An unreadable set is tried again on the next run rather than cached as empty")
    func failedSetsAreRetried() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addCorruptProject(named: "Broken Project")
            let indexer = Self.indexer(library, database)

            _ = try await indexer.refresh(roots: [library.root])
            let second = try await indexer.refresh(roots: [library.root])

            #expect(second.setsParsed == 1)
            #expect(second.setsFromCache == 0)
            #expect(second.failures.count == 1)
        }
    }

    // MARK: - Pack libraries

    @Test("Pack libraries are skipped by default and included when the switch is on")
    func packLibrariesAreExcludedByDefault() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            try library.addPackLibrary(named: "Sound Pack")
            try library.addFactoryPacks()

            let summary = try await Self.indexer(library, database).refresh(roots: [library.root])
            #expect(summary.projectsIndexed == 1)
            #expect(try await database.library.projects().map(\.displayName) == ["Night Bus Home"])

            let including = Self.indexer(library, database) { $0.excludesPackLibraries = false }
            _ = try await including.refresh(roots: [library.root])
            let names = Set(try await database.library.projects().map(\.displayName))
            #expect(names.contains("Sound Pack"))
            #expect(names.contains("Kit Project"))
            #expect(names.contains("Factory Packs"))
            #expect(names.contains("Night Bus Home"))
        }
    }

    @Test("A pack library handed in as the root itself is skipped too")
    func aPackRootIsSkipped() async throws {
        try await withIndexerTestLibrary { library, database in
            let pack = try library.addPackLibrary(named: "Sound Pack")

            let summary = try await Self.indexer(library, database).refresh(roots: [pack])
            #expect(summary.projectsIndexed == 0)
            #expect(try await database.library.projects().isEmpty)
        }
    }

    // MARK: - The parse cache

    @Test("A second run re-parses nothing and keeps every parsed row")
    func secondRunComesEntirelyFromTheCache() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home")
            let indexer = Self.indexer(library, database)

            let first = try await indexer.refresh(roots: [library.root])
            #expect(first.setsParsed == 5)
            #expect(first.setsFromCache == 0)

            let second = try await indexer.refresh(roots: [library.root])
            #expect(second.setsParsed == 0)
            #expect(second.setsFromCache == 5)
            #expect(second.failures.isEmpty)
            #expect(second.projectsIndexed == 1)
            // The cached run still reports the library's health.
            #expect(second.missingSampleCount == 5)

            // A cache hit writes the stored row back unchanged: nothing is nulled out and the
            // sample and plugin rows are left alone.
            let projectID = try #require(try await database.library.projects().first?.id)
            let current = try #require(try await database.library.currentSet(projectID: projectID))
            #expect(current.tempo == 139.5)
            #expect(current.liveVersion == "Ableton Live 12.4.17")
            #expect(current.trackCount == 9)
            #expect(current.parsedDetails?.sessionClipCount == 7)
            #expect(try await database.library.samples(setID: current.id!).count == 10)
            #expect(try await database.library.pluginUses(setID: current.id!).count == 4)
            #expect(try await database.library.sets(projectID: projectID).count == 5)
        }
    }

    @Test("Only the set whose modification time moved is re-parsed")
    func changedSetsAreReparsed() async throws {
        try await withIndexerTestLibrary { library, database in
            let folder = try library.addFixtureProject(named: "Night Bus Home")
            let indexer = Self.indexer(library, database)
            _ = try await indexer.refresh(roots: [library.root])

            try library.touch(
                folder.appendingPathComponent("Night Bus Home.als"),
                modified: Date(timeIntervalSince1970: 1_700_000_000))

            let second = try await indexer.refresh(roots: [library.root])
            #expect(second.setsParsed == 1)
            #expect(second.setsFromCache == 4)

            let projectID = try #require(try await database.library.projects().first?.id)
            let current = try #require(try await database.library.currentSet(projectID: projectID))
            #expect(current.mtime == 1_700_000_000)
            #expect(current.tempo == 139.5)
        }
    }

    // MARK: - Cancellation

    @Test("Cancelling a run stops it part-way")
    func cancellationStopsTheRun() async throws {
        try await withIndexerTestLibrary { library, database in
            for index in 0..<30 {
                let folder = library.project("Project \(index)")
                try library.write("x", to: folder.appendingPathComponent("Set \(index).als"))
            }

            let indexer = Self.indexer(library, database) { $0.projectsPerSaveBatch = 1 }
            let root = library.root
            let box = CancellationBox()
            let task = Task { [box, root] in
                try await indexer.refresh(roots: [root]) { report in
                    if report.setsParsed >= 1 { box.cancel() }
                }
            }
            box.adopt(task)

            await #expect(throws: CancellationError.self) {
                _ = try await task.value
            }
            let saved = try await database.library.projects().count
            #expect(saved < 30, "the run must stop part-way, saved \(saved) of 30")
        }
    }

    @Test("A run cancelled before it starts does no work at all")
    func cancellationBeforeTheScanDoesNothing() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            let indexer = Self.indexer(library, database)
            let root = library.root

            let task = Task {
                while !Task.isCancelled { await Task.yield() }
                return try await indexer.refresh(roots: [root])
            }
            task.cancel()

            await #expect(throws: CancellationError.self) {
                _ = try await task.value
            }
            #expect(try await database.library.projects().isEmpty)
        }
    }

    // MARK: - One project at a time

    @Test("refreshProject indexes just that folder")
    func refreshesOneProject() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            let other = try library.addFixtureProject(named: "Dusty Garage", keepingBackups: false)

            let indexer = Self.indexer(library, database)
            try await indexer.refreshProject(at: other)

            #expect(try await database.library.projects().map(\.displayName) == ["Dusty Garage"])

            // And a second pass over the same folder costs nothing.
            let summary = try await indexer.refreshProject(at: other, progress: { _ in })
            #expect(summary.setsFromCache == 1)
            #expect(summary.setsParsed == 0)
        }
    }

    @Test("Backups can be left out of a run")
    func backupsCanBeSkipped() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home")

            let indexer = Self.indexer(library, database) { $0.parsesBackups = false }
            let summary = try await indexer.refresh(roots: [library.root])

            #expect(summary.setsParsed == 1)
            let projectID = try #require(try await database.library.projects().first?.id)
            let sets = try await database.library.sets(projectID: projectID)
            #expect(sets.count == 1)
            #expect(sets.allSatisfy { !$0.isBackup })
        }
    }

    @Test("A backup set resolves its samples against the project folder, not against Backup/")
    func backupsResolveAgainstTheProjectFolder() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home")
            try await Self.indexer(library, database).refresh(roots: [library.root])

            let projectID = try #require(try await database.library.projects().first?.id)
            let backups = try await database.library.sets(projectID: projectID).filter(\.isBackup)
            #expect(backups.count == 4)

            // The two most recent backups carry the same five in-project Crop refs as the current
            // set; they can only resolve if `Backup/` was not mistaken for the project folder.
            //
            // Ordered by the `[YYYY-MM-DD HHMMSS]` stamp in the name, not by mtime: a fresh
            // `git checkout` stamps every fixture file with the checkout time, so `max(by: mtime)`
            // picks an arbitrary backup there and this test would fail on CI but pass locally.
            // `DiscoveredProject.backups` is documented as stamp-ordered for the same reason.
            let newest = try #require(
                backups
                    .compactMap { set -> (BackupStamp, SetFileRecord)? in
                        let name = URL(fileURLWithPath: set.path).lastPathComponent
                        guard let parsed = BackupFileName.parse(name) else { return nil }
                        return (parsed.stamp, set)
                    }
                    .max { $0.0 < $1.0 }?
                    .1)
            let samples = try await database.library.samples(setID: newest.id!)
            #expect(samples.filter { $0.status == .inProject }.count == 5)
        }
    }

    // MARK: - User data

    @Test("Re-indexing never touches what the user typed")
    func rescanningKeepsUserData() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            let indexer = Self.indexer(library, database)
            _ = try await indexer.refresh(roots: [library.root])

            let projectID = try #require(try await database.library.projects().first?.id)
            try await database.userData.setStatus(.mixing, projectID: projectID)
            try await database.userData.setRating(4, projectID: projectID)
            try await database.userData.setNotes("vocal needs riding", projectID: projectID)
            try await database.userData.setTags(["ukg"], projectID: projectID)

            _ = try await indexer.refresh(roots: [library.root])

            let project = try #require(try await database.library.project(id: projectID))
            #expect(project.status == .mixing)
            #expect(project.rating == 4)
            #expect(project.notes == "vocal needs riding")
            #expect(try await database.userData.tags(projectID: projectID) == ["ukg"])
        }
    }

    @Test("A project that has gone missing keeps its row and its user data")
    func disappearedProjectsAreNotPruned() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home", keepingBackups: false)
            let doomed = try library.addFixtureProject(named: "Dusty Garage", keepingBackups: false)
            let indexer = Self.indexer(library, database)
            _ = try await indexer.refresh(roots: [library.root])

            try FileManager().removeItem(at: doomed)
            let summary = try await indexer.refresh(roots: [library.root])

            #expect(summary.projectsIndexed == 1)
            #expect(try await database.library.projects().count == 2)
        }
    }
}

/// Lets a progress callback cancel the task that is driving it, whichever of the two wins the race.
final class CancellationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelTask: (@Sendable () -> Void)?
    private var requested = false

    func adopt<Success, Failure>(_ task: Task<Success, Failure>) {
        lock.lock()
        defer { lock.unlock() }
        cancelTask = { task.cancel() }
        if requested { cancelTask?() }
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        requested = true
        cancelTask?()
    }
}
