import Foundation
import Testing
@testable import ShelfCore

@Suite("Step 1: the check")
struct ArchiveCheckTests {
    private func input(missing: Int, found: Int) -> ProjectScanInput {
        var samples: [SampleRefRecord] = []
        for index in 0..<found {
            samples.append(SampleRefRecord(
                path: "/library/found-\(index).wav",
                resolvedPath: "/library/found-\(index).wav",
                status: .inProject))
        }
        for index in 0..<missing {
            samples.append(SampleRefRecord(path: "/gone/missing-\(index).wav", status: .missing))
        }
        return ProjectScanInput(
            folderPath: "/tmp/Night Bus Home",
            displayName: "Night Bus Home",
            sets: [
                SetScanInput(
                    setFile: SetFileRecord(
                        path: "/tmp/Night Bus Home/A.als",
                        contentHash: "aaa",
                        liveVersion: "12.4.17"),
                    samples: samples,
                    contentParsed: true),
            ],
            // With "include all set versions" off, the current set is the only one staged, so a
            // project with no current set at all would have nothing to check.
            currentSetPath: "/tmp/Night Bus Home/A.als")
    }

    private func runner(
        _ database: ShelfDatabase,
        options: ArchiveCollectOptions = ArchiveCollectOptions()
    ) -> ArchiveRunner {
        ArchiveRunner(
            database: database,
            collector: ArchiveCollector(options: options),
            zip: NullZip())
    }

    @Test func aProjectWithNothingMissingCanBeArchived() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(input(missing: 0, found: 5))
            let check = try await runner(database).check(projectID: projectID)

            #expect(check.canArchive)
            #expect(check.missingSampleCount == 0)
            #expect(check.foundCount == 5)
            #expect(check.sampleCount == 5)
            #expect(check.liveVersion == "12.4.17")
            #expect(check.summary == "5 found, 0 missing")
        }
    }

    /// DESIGN.md §6.1: "Block if any sample is missing."
    @Test func oneMissingSampleBlocksTheArchive() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(input(missing: 1, found: 4))
            let check = try await runner(database).check(projectID: projectID)

            #expect(!check.canArchive)
            #expect(check.missingSampleCount == 1)
            #expect(check.missingSampleNames == ["missing-0.wav"])
        }
    }

    /// The check names what is missing, not just how many — "3 files missing" sends somebody
    /// hunting through a project; a file name tells them where to look.
    @Test func theCheckNamesWhatIsMissing() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(input(missing: 3, found: 2))
            let check = try await runner(database).check(projectID: projectID)
            #expect(check.missingSampleNames.count == 3)
            #expect(check.summary == "2 found, 3 missing")
        }
    }

    @Test func anUnknownProjectIsAnErrorRatherThanAnEmptyCheck() async throws {
        try await withTempDatabase { database in
            await #expect(throws: ArchiveRunnerError.unknownProject(id: 404)) {
                _ = try await runner(database).check(projectID: 404)
            }
        }
    }

    /// The thing the runner exists to guarantee: a blocked check stops the run before anything is
    /// staged, zipped or copied.
    @Test func aBlockedCheckStopsTheRunBeforeAnythingIsWritten() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(input(missing: 2, found: 1))
            let staging = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("shelf-runner-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager().removeItem(at: staging) }

            await #expect(throws: ArchiveRunnerError.blockedByMissingSamples(count: 2)) {
                _ = try await runner(database).run(
                    projectID: projectID,
                    projectFolder: URL(fileURLWithPath: "/tmp/Night Bus Home"),
                    destinations: [],
                    stagingRoot: staging,
                    manifest: { _ in
                        ArchiveManifest(
                            projectName: "Night Bus Home",
                            archivedOn: Date(timeIntervalSince1970: 0),
                            timeZone: TimeZone(identifier: "UTC")!,
                            sets: [], plugins: [], notes: "", tags: [], rating: nil,
                            sizes: .init(projectBytes: 0, librarySampleBytes: 0, coreLibraryBytes: 0),
                            files: [])
                    })
            }

            // Nothing was staged, and no archive row was written.
            #expect(!FileManager().fileExists(atPath: staging.path))
            #expect(try await database.archives.archives(projectID: projectID).isEmpty)
        }
    }

    @Test func theErrorSaysWhatToDoAboutIt() {
        let one = ArchiveRunnerError.blockedByMissingSamples(count: 1).description
        #expect(one.contains("1 sample is missing"))
        #expect(one.lowercased().contains("live"))
        #expect(ArchiveRunnerError.blockedByMissingSamples(count: 3).description
            .contains("3 samples are missing"))
    }

    // MARK: - The sets the check looks at (GitHub #45)

    /// The bug, on the fixture. The current set uses five User Library samples; the four
    /// auto-backups between them use ten (fixtures/README.md). A check that joined through
    /// `project.current_set_id` answered "5 missing" for both, so step 1 said the archive was fine
    /// and step 2 then aborted on five samples nobody had been told about.
    @Test("Turning on Live's auto-backups widens the check from five samples to ten")
    func theCheckFollowsTheCollectOptions() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home")
            try await library.indexer(database)
                .refresh(roots: [library.root])
            let projectID = try #require(try await database.library.projects().first?.id)

            // Default options: all set versions, but not Live's `Backup/` folder. The project's one
            // non-backup set is the only thing going in the zip.
            let currentOnly = try await runner(database).check(projectID: projectID)
            #expect(currentOnly.setCount == 1)
            #expect(currentOnly.missingSampleCount == 5)
            #expect(currentOnly.foundCount == 5)
            #expect(currentOnly.summary == "5 found, 5 missing")

            var options = ArchiveCollectOptions()
            options.includesLiveBackupFolder = true
            let withBackups = try await runner(database, options: options)
                .check(projectID: projectID)
            #expect(withBackups.setCount == 5)
            #expect(withBackups.missingSampleCount == 10)
            // The five Crop samples the current set uses, plus the stem-separated vocal only the
            // two oldest backups reference.
            #expect(withBackups.foundCount == 6)
            #expect(Set(withBackups.missingSampleNames).count == 10,
                    "one name per missing file, not one per reference to it")
        }
    }

    /// The narrow option, which has the same hazard from the other side: with all set versions off
    /// the zip carries one `.als`, so blocking on a sample only an old version wants would refuse
    /// an archive that is perfectly fine.
    @Test("With all set versions off the check sees only the current set")
    func theCheckNarrowsWithTheOptions() async throws {
        try await withIndexerTestLibrary { library, database in
            try library.addFixtureProject(named: "Night Bus Home")
            try await library.indexer(database)
                .refresh(roots: [library.root])
            let projectID = try #require(try await database.library.projects().first?.id)

            var options = ArchiveCollectOptions()
            options.includesAllSetVersions = false
            options.includesLiveBackupFolder = true
            let check = try await runner(database, options: options).check(projectID: projectID)

            #expect(check.setCount == 1)
            #expect(check.missingSampleCount == 5)
            #expect(check.foundCount == 5)
        }
    }

    /// Two set versions referencing the same sample are one sample to the person reading the
    /// number: the archive carries one copy of it, and "35 missing" for ten absent files would
    /// send somebody hunting for twenty-five that never existed.
    @Test("A sample several set versions share is counted once")
    func samplesAreCountedPerFileNotPerReference() async throws {
        try await withTempDatabase { database in
            let sample = SampleRefRecord(
                path: "/gone/shared.wav", relativePath: "Samples/shared.wav", status: .missing)
            let projectID = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Night Bus Home",
                displayName: "Night Bus Home",
                sets: [
                    SetScanInput(
                        setFile: SetFileRecord(path: "/tmp/Night Bus Home/A.als", contentHash: "a"),
                        samples: [sample, sample],
                        contentParsed: true),
                    SetScanInput(
                        setFile: SetFileRecord(path: "/tmp/Night Bus Home/B.als", contentHash: "b"),
                        samples: [sample],
                        contentParsed: true),
                ],
                currentSetPath: "/tmp/Night Bus Home/B.als"))

            let check = try await runner(database).check(projectID: projectID)
            #expect(check.setCount == 2)
            #expect(check.missingSampleCount == 1)
            #expect(check.missingSampleNames == ["shared.wav"])
        }
    }

    /// §4.8's unfilled Drum Rack cell. It names no file, so it is neither found nor missing — the
    /// real library holds four of them, and counting them as found would inflate every total.
    @Test("An empty sample slot is neither found nor missing")
    func emptySampleSlotsAreNotCounted() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Night Bus Home",
                displayName: "Night Bus Home",
                sets: [
                    SetScanInput(
                        setFile: SetFileRecord(path: "/tmp/Night Bus Home/A.als", contentHash: "a"),
                        samples: [
                            SampleRefRecord(
                                path: "/project/kick.wav",
                                resolvedPath: "/project/kick.wav",
                                status: .inProject),
                            SampleRefRecord(status: .unspecified),
                            SampleRefRecord(status: .unspecified),
                        ],
                        contentParsed: true),
                ],
                currentSetPath: "/tmp/Night Bus Home/A.als"))

            let check = try await runner(database).check(projectID: projectID)
            #expect(check.sampleCount == 1)
            #expect(check.summary == "1 found, 0 missing")
        }
    }

    /// `current_set_id` is nullable, and with all set versions off a nil one would exclude every
    /// set in the project and check nothing at all. `ArchiveCollector.plan` falls back to §4.1's
    /// most recently modified non-backup set; so does this.
    @Test("A project with no recorded current set falls back to the newest non-backup set")
    func aProjectWithNoCurrentSetStillChecksOne() async throws {
        try await withTempDatabase { database in
            let projectID = try await database.library.save(ProjectScanInput(
                folderPath: "/tmp/Night Bus Home",
                displayName: "Night Bus Home",
                sets: [
                    SetScanInput(
                        setFile: SetFileRecord(
                            path: "/tmp/Night Bus Home/A.als", size: 1, mtime: 100, contentHash: "a"),
                        samples: [SampleRefRecord(path: "/gone/old.wav", status: .missing)],
                        contentParsed: true),
                    SetScanInput(
                        setFile: SetFileRecord(
                            path: "/tmp/Night Bus Home/B.als", size: 1, mtime: 200, contentHash: "b"),
                        samples: [SampleRefRecord(path: "/gone/new.wav", status: .missing)],
                        contentParsed: true),
                ],
                currentSetPath: nil))

            var options = ArchiveCollectOptions()
            options.includesAllSetVersions = false
            let check = try await runner(database, options: options).check(projectID: projectID)

            #expect(check.setCount == 1)
            #expect(check.missingSampleNames == ["new.wav"])
        }
    }

    @Test func theStepsAreTheOnesTheSpecNames() {
        #expect(ArchiveRunner.Step.allCases.map(\.title) == [
            "Check", "Collect all samples", "Zip it up", "Copy and verify", "Afterwards",
        ])
    }
}

/// A `ZipArchiving` that is never reached by these tests: the check blocks first.
private struct NullZip: ZipArchiving {
    func makeZip(of folder: URL, at zipFile: URL) throws -> ZipArchiveResult {
        ZipArchiveResult(zipFile: zipFile, size: 0, sha256: String(repeating: "0", count: 64))
    }

    @discardableResult
    func extract(_ zipFile: URL, into folder: URL) throws -> ZipExtraction {
        ZipExtraction(folder: folder, fileCount: 0, bytesExtracted: 0, topLevelEntries: [])
    }

    func verify(_ zipFile: URL, scratchRoot: URL?) throws -> ZipVerification {
        ZipVerification(
            zipFile: zipFile, fileCount: 0, bytesExtracted: 0, topLevelEntries: [],
            isIntact: false, message: nil)
    }
}
