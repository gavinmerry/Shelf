import Foundation
import ShelfCore
import Testing
@testable import ShelfPlatform

/// DESIGN.md §10's bar for Phase 2, as one run:
///
/// > Archiving the fixture produces a zip that, extracted into a clean folder, has every sample
/// > present and the rewritten sets parse with zero missing.
///
/// This lives in `ShelfPlatformTests` because the zip is `ditto` and therefore Darwin-only, and
/// `ShelfCoreTests` cannot see `ShelfPlatform`. It is the only test that runs collect, the zip and
/// the read-back together; everything it leans on is unit-tested separately.
@Suite("Archiving the fixture, end to end")
struct ArchiveEndToEndTests {
    // MARK: - A world to archive

    /// The fixture, copied somewhere writable, plus a stand-in User Library.
    ///
    /// The fixture's five User Library samples are deliberately absent from the repo
    /// (`fixtures/README.md`), which is what makes it a missing-sample test case. Archiving
    /// requires them present (§6.1 blocks on a missing sample), so the stand-ins are written here.
    private struct World {
        var root: URL
        var project: URL
        var userLibrary: URL
        var staging: URL
    }

    private func withWorld<T>(_ body: (World) throws -> T) throws -> T {
        let fileManager = FileManager()
        // Not under /tmp: that is a symlink to /private/tmp, and path comparisons that normalise
        // one and not the other are a known trap in this codebase.
        let root = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/shelf-archive-e2e-\(UUID().uuidString)",
                                    isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let project = root.appendingPathComponent("Triple Point - UKG Idea 2", isDirectory: true)
        try fileManager.copyItem(at: PlatformFixture.triplePoint, to: project)

        let userLibrary = root.appendingPathComponent("User Library", isDirectory: true)
        try writeStandIns(for: project, into: userLibrary)

        let staging = root.appendingPathComponent("staging", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)

        return try body(World(root: root, project: project, userLibrary: userLibrary, staging: staging))
    }

    /// One stand-in per `RelativePathType` 6 reference the staged sets will ask for.
    ///
    /// The current set uses five; the October and December backups between them reference ten, so
    /// a library with only five stand-ins makes the run abort when the backups are staged.
    @discardableResult
    private func writeStandIns(for project: URL, into userLibrary: URL) throws -> Int {
        let fileManager = FileManager()
        var written = 0
        for setURL in try setFiles(in: project) {
            let document = try ALSParser.parse(fileURL: setURL)
            for reference in document.sampleRefs {
                guard reference.relativePathType == 6, let relative = reference.relativePath,
                      !relative.isEmpty else { continue }
                let target = userLibrary.appendingPathComponent(relative)
                guard !fileManager.fileExists(atPath: target.path) else { continue }
                try fileManager.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Distinct bytes per file, so a sample repointed at the wrong one is detectable.
                try Data("stand-in for \(relative)".utf8).write(to: target)
                written += 1
            }
        }
        return written
    }

    private func setFiles(in project: URL) throws -> [URL] {
        let fileManager = FileManager()
        var found: [URL] = []
        guard let walker = fileManager.enumerator(at: project, includingPropertiesForKeys: nil)
        else { return [] }
        while let url = walker.nextObject() as? URL {
            if ProjectLayout.isSetFile(url) { found.append(url) }
        }
        return found.sorted { $0.path < $1.path }
    }

    // MARK: - The run

    @Test func theFixtureArchivesToAZipThatExtractsWithEverySamplePresent() throws {
        try withWorld { world in
            let collector = ArchiveCollector(
                options: ArchiveCollectOptions(),
                userLibraryRoot: world.userLibrary,
                packRoots: [])

            // 1–2. Plan and collect into staging.
            let stagingProject = ArchiveCollector.stagingFolder(
                forProjectNamed: world.project.lastPathComponent, in: world.staging)
            let plan = try collector.plan(
                projectFolder: world.project, stagingFolder: stagingProject)
            let report = try collector.collect(plan)

            #expect(report.setsVerified.count == report.setsRewritten.count)
            #expect(report.filesCopied > 0)

            // 3. Zip it.
            let archiver = DittoZipArchiver()
            let zipFile = world.root.appendingPathComponent(
                ArchiveZipName.make(
                    projectName: world.project.lastPathComponent,
                    archivedOn: Date(timeIntervalSince1970: 1_797_986_971),
                    timeZone: TimeZone(identifier: "UTC")!))
            let made = try archiver.makeZip(of: report.stagingFolder, at: zipFile)
            #expect(made.size > 0)

            // 4. Extract into a clean folder, as a stranger on another Mac would.
            let clean = world.root.appendingPathComponent("clean", isDirectory: true)
            let extraction = try archiver.extract(zipFile, into: clean)
            #expect(extraction.topLevelEntries.count == 1)
            let extracted = clean.appendingPathComponent(extraction.topLevelEntries[0])

            // 5. Every set in the extracted copy parses with zero missing samples — resolved
            //    against the extracted folder alone, with no User Library and no packs, because
            //    that is all the next Mac is promised to have.
            let sets = try setFiles(in: extracted)
            #expect(!sets.isEmpty)

            var checked = 0
            for setURL in sets {
                let document = try ALSParser.parse(fileURL: setURL)
                let resolver = ALSSampleResolver(
                    roots: ALSSampleRoots(
                        projectFolder: extracted, userLibrary: nil, packRoots: []))
                let resolution = resolver.resolve(document)
                let missing = resolution.samples.filter { $0.location == .missing }
                #expect(
                    missing.isEmpty,
                    "\(setURL.lastPathComponent) is missing \(missing.count) samples after extraction")
                checked += resolution.samples.count
            }
            #expect(checked > 0, "no samples were checked, so this proved nothing")
        }
    }

    /// The demanding version: with Live's `Backup/` folder included, four more sets are staged
    /// and rewritten.
    ///
    /// Those four between them reference **ten** unique `RelativePathType 6` samples, not the five
    /// the current set uses — so this is the case where a fake User Library holding only the
    /// current set's five would abort the run, and the case where a cross-assigned rewrite has
    /// four more chances to go wrong.
    @Test func everySetVersionAlsoResolvesWhenLivesBackupsAreIncluded() throws {
        try withWorld { world in
            var options = ArchiveCollectOptions()
            options.includesLiveBackupFolder = true
            let collector = ArchiveCollector(
                options: options, userLibraryRoot: world.userLibrary, packRoots: [])

            let staging = ArchiveCollector.stagingFolder(
                forProjectNamed: world.project.lastPathComponent, in: world.staging)
            let report = try collector.collect(
                try collector.plan(projectFolder: world.project, stagingFolder: staging))

            let archiver = DittoZipArchiver()
            let zipFile = world.root.appendingPathComponent("with-backups.zip")
            try archiver.makeZip(of: report.stagingFolder, at: zipFile)
            let clean = world.root.appendingPathComponent("clean", isDirectory: true)
            let extraction = try archiver.extract(zipFile, into: clean)
            let extracted = clean.appendingPathComponent(extraction.topLevelEntries[0])

            let sets = try setFiles(in: extracted)
            #expect(sets.count == 5, "expected the current set and four backups, got \(sets.count)")

            var checked = 0
            for setURL in sets {
                let document = try ALSParser.parse(fileURL: setURL)
                let resolution = ALSSampleResolver(
                    roots: ALSSampleRoots(projectFolder: extracted, userLibrary: nil, packRoots: []))
                    .resolve(document)
                let missing = resolution.samples.filter { $0.location == .missing }
                #expect(
                    missing.isEmpty,
                    "\(setURL.lastPathComponent) is missing \(missing.count) samples after extraction")
                checked += resolution.samples.count
            }
            // Four backups carry far more references than the current set's ten.
            #expect(checked > 20, "only \(checked) samples checked across \(sets.count) sets")
        }
    }

    /// Principle 1, over the whole pipeline: the project and the sample library are read, never
    /// written. `ProjectsAreReadOnlyTests` proves this for indexing; archive is the one feature
    /// that writes `.als` files at all, so it needs its own proof.
    @Test func afullArchiveRunLeavesTheProjectAndTheSampleLibraryUntouched() throws {
        try withWorld { world in
            let beforeProject = try PlatformTreeFingerprint.read(world.project)
            let beforeLibrary = try PlatformTreeFingerprint.read(world.userLibrary)

            let collector = ArchiveCollector(
                options: ArchiveCollectOptions(),
                userLibraryRoot: world.userLibrary,
                packRoots: [])
            let stagingProject = ArchiveCollector.stagingFolder(
                forProjectNamed: world.project.lastPathComponent, in: world.staging)
            let report = try collector.collect(
                try collector.plan(projectFolder: world.project, stagingFolder: stagingProject))
            try DittoZipArchiver().makeZip(
                of: report.stagingFolder,
                at: world.root.appendingPathComponent("out.zip"))

            let projectChanges = try PlatformTreeFingerprint.read(world.project)
                .differences(from: beforeProject)
            let libraryChanges = try PlatformTreeFingerprint.read(world.userLibrary)
                .differences(from: beforeLibrary)

            #expect(projectChanges.isEmpty, "archive changed the project:\n\(projectChanges.joined(separator: "\n"))")
            #expect(libraryChanges.isEmpty, "archive changed the library:\n\(libraryChanges.joined(separator: "\n"))")
        }
    }
}
