import Foundation
import Testing
@testable import ShelfCore

/// A `ZipArchiving` that does not shell out, so these tests can run in the portable target.
/// `DittoZipArchiverTests` covers the real one.
private struct FakeZip: ZipArchiving, @unchecked Sendable {
    /// Verification answers, by zip file name. Anything unlisted is intact.
    var intact: Bool = true

    func makeZip(of folder: URL, at zipFile: URL) throws -> ZipArchiveResult {
        let bytes = Data("zip of \(folder.lastPathComponent)".utf8)
        try FileManager().createDirectory(
            at: zipFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: zipFile)
        return ZipArchiveResult(
            zipFile: zipFile, size: Int64(bytes.count), sha256: FileHash.sha256Hex(bytes))
    }

    @discardableResult
    func extract(_ zipFile: URL, into folder: URL) throws -> ZipExtraction {
        try FileManager().createDirectory(at: folder, withIntermediateDirectories: true)
        return ZipExtraction(
            folder: folder, fileCount: 3, bytesExtracted: 300, topLevelEntries: ["Night Bus Home"])
    }

    func verify(_ zipFile: URL, scratchRoot: URL?) throws -> ZipVerification {
        ZipVerification(
            zipFile: zipFile,
            fileCount: intact ? 3 : 0,
            bytesExtracted: intact ? 300 : 0,
            topLevelEntries: intact ? ["Night Bus Home"] : [],
            isIntact: intact,
            message: intact ? nil : "The zip extracted to nothing at all")
    }
}

@Suite("Copying an archive to a destination")
struct ArchiveCopierTests {
    private let now = Date(timeIntervalSince1970: 1_797_986_971)

    private struct World {
        var root: URL
        var destination: URL
        var zipFile: URL
    }

    private func withWorld<T>(_ body: (World) async throws -> T) async throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-copier-\(UUID().uuidString)", isDirectory: true)
        let destination = root.appendingPathComponent("Destination", isDirectory: true)
        try FileManager().createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager().removeItem(at: root) }

        let zipFile = root.appendingPathComponent("Night Bus Home (archived 2026-12-23).zip")
        try Data("the archive bytes".utf8).write(to: zipFile)
        return try await body(World(root: root, destination: destination, zipFile: zipFile))
    }

    private func seed(
        _ database: ShelfDatabase,
        _ world: World,
        kind: DestinationKind = .external
    ) async throws -> (ArchiveRecord, DestinationRecord) {
        let projectID = try await makeProject(database, folderPath: "/tmp/Night Bus Home")
        let archive = try await database.archives.record(
            ArchiveRecord(
                projectID: projectID,
                zipName: world.zipFile.lastPathComponent,
                size: Int64(try Data(contentsOf: world.zipFile).count),
                sha256: try FileHash.sha256Hex(contentsOf: world.zipFile),
                createdAt: now))
        let destination = try await database.destinations.add(
            kind: kind, name: "T7", path: world.destination.path)
        return (archive, destination)
    }

    private func copier(_ database: ShelfDatabase, intact: Bool = true) -> ArchiveCopier {
        ArchiveCopier(database: database, zip: FakeZip(intact: intact))
    }

    // MARK: - The happy path

    @Test func aCopyLandsUnderShelfBackupsAndVerifies() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                let (archive, destination) = try await seed(database, world)

                let outcome = try await copier(database).copy(
                    archive: archive, zipFile: world.zipFile, to: destination, now: now,
                    sleep: { _ in }, clock: { now })

                #expect(outcome.state == .verified)
                #expect(outcome.isVerified)
                #expect(outcome.bytesCopied > 0)

                // Everything Shelf writes to a destination lives under the one folder.
                let landed = DestinationLayout.archivesFolder(in: world.destination)
                    .appendingPathComponent(world.zipFile.lastPathComponent)
                #expect(FileManager().fileExists(atPath: landed.path))
                #expect(try FileManager().contentsOfDirectory(atPath: world.destination.path)
                    == [DestinationLayout.storeFolderName])
            }
        }
    }

    @Test func theCopyIsRecordedAgainstTheArchiveAndDestination() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                let (archive, destination) = try await seed(database, world)
                try await copier(database).copy(
                    archive: archive, zipFile: world.zipFile, to: destination, now: now,
                    sleep: { _ in }, clock: { now })

                let copies = try await database.archives.copies(archiveID: try #require(archive.id))
                #expect(copies.count == 1)
                #expect(copies[0].state == .verified)
                #expect(copies[0].verifiedAt != nil)
                #expect(copies[0].destinationID == destination.id)
            }
        }
    }

    // MARK: - Verification (principle 4)

    /// The whole reason the copier re-reads: a copy that did not land correctly must not be
    /// recorded as verified, because §6.5 moves the original to the Bin once copies verify.
    @Test func aCorruptedCopyFailsRatherThanVerifying() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                let (archive, destination) = try await seed(database, world)
                // A copier whose bytes do not match what was promised.
                let corrupting = ArchiveCopier(
                    database: database,
                    zip: FakeZip(),
                    copyBytes: { _, target in
                        try Data("not the archive".utf8).write(to: target)
                        return 15
                    })

                let outcome = try await corrupting.copy(
                    archive: archive, zipFile: world.zipFile, to: destination, now: now,
                    sleep: { _ in }, clock: { now })

                #expect(outcome.state == .failed)
                #expect(!outcome.isVerified)
                #expect(outcome.message?.isEmpty == false)
            }
        }
    }

    /// A zip whose checksum is right but which will not read back is still a failure.
    @Test func aZipThatWillNotExtractFailsVerification() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                let (archive, destination) = try await seed(database, world)

                let outcome = try await copier(database, intact: false).copy(
                    archive: archive, zipFile: world.zipFile, to: destination, now: now,
                    sleep: { _ in }, clock: { now })

                #expect(outcome.state == .failed)
            }
        }
    }

    // MARK: - Cloud destinations (§6.4)

    /// A folder a cloud app syncs may still be uploading, and Shelf is not allowed to watch that
    /// (principle 6). A cloud copy whose file is still changing must NOT reach `verified` — §6.5
    /// would then move the original to the Bin on the strength of an unfinished upload.
    @Test func aCloudCopyThatIsStillChangingDoesNotVerify() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                let (archive, destination) = try await seed(database, world, kind: .cloud)

                // A file that grows every time it is looked at never settles.
                let lock = NSLock()
                nonisolated(unsafe) var size: Int64 = 0
                let observe: FileSettlePolicy.Observer = { _ in
                    lock.lock(); defer { lock.unlock() }
                    size += 1
                    return FileObservation(size: size, modified: self.now)
                }
                let clock = ClockBox(now)

                let outcome = try await copier(database).copy(
                    archive: archive, zipFile: world.zipFile, to: destination, now: now,
                    observe: observe,
                    sleep: { clock.advance($0) },
                    clock: { clock.now })

                #expect(outcome.state == .syncing)
                #expect(!outcome.isVerified)
            }
        }
    }

    /// A settled cloud copy is still not called verified on the first pass — that is what the
    /// re-check is for, and what keeps "verified" meaning something.
    @Test func aSettledCloudCopyVerifiesOnRecheckNotOnTheFirstPass() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                let (archive, destination) = try await seed(database, world, kind: .cloud)
                let steady: FileSettlePolicy.Observer = { _ in
                    FileObservation(size: 17, modified: Date(timeIntervalSince1970: 0))
                }
                let clock = ClockBox(now)
                let subject = copier(database)

                let first = try await subject.copy(
                    archive: archive, zipFile: world.zipFile, to: destination, now: now,
                    observe: steady, sleep: { clock.advance($0) }, clock: { clock.now })
                #expect(first.state == .syncing)

                let second = try await subject.recheck(
                    archive: archive, on: destination, now: now,
                    observe: steady, sleep: { clock.advance($0) }, clock: { clock.now })
                #expect(second.state == .verified)
            }
        }
    }

    // MARK: - Repeat copies

    @Test func copyingTheSameArchiveTwiceDoesNotMakeASecondRow() async throws {
        try await withWorld { world in
            try await withTempDatabase { database in
                let (archive, destination) = try await seed(database, world)
                let subject = copier(database)

                try await subject.copy(
                    archive: archive, zipFile: world.zipFile, to: destination, now: now,
                    sleep: { _ in }, clock: { now })
                let second = try await subject.copy(
                    archive: archive, zipFile: world.zipFile, to: destination, now: now,
                    sleep: { _ in }, clock: { now })

                #expect(second.alreadyPresent)
                #expect(try await database.archives.copies(archiveID: try #require(archive.id)).count == 1)
            }
        }
    }

    @Test func theZipGoesUnderArchivesInTheStoreFolder() {
        #expect(ArchiveCopier.relativePath(ofZipNamed: "A (archived 2026-12-23).zip")
            == "archives/A (archived 2026-12-23).zip")
    }
}

/// A clock a fake sleeper drives, so a settle loop terminates without real waiting.
private final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ start: Date) { value = start }
    var now: Date { lock.lock(); defer { lock.unlock() }; return value }
    func advance(_ seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }; value = value.addingTimeInterval(seconds)
    }
}
