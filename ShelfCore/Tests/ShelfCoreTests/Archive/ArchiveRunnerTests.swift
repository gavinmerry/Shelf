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
            // `missingSamples(projectID:)` joins through `project.current_set_id`, so a project
            // with no current set reports nothing missing however many missing rows it has.
            currentSetPath: "/tmp/Night Bus Home/A.als")
    }

    private func runner(_ database: ShelfDatabase) -> ArchiveRunner {
        ArchiveRunner(
            database: database,
            collector: ArchiveCollector(options: ArchiveCollectOptions()),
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
