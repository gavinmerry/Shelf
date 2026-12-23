import Foundation
import Testing
@testable import ShelfCore

@Suite("Finding duplicate samples")
struct DuplicateSampleFinderTests {
    private let nightBus = "/Music/Projects/Night Bus Home"
    private let lowlands = "/Music/Projects/Lowlands"

    private var projects: [DuplicateSampleProject] {
        [
            DuplicateSampleProject(id: 1, name: "Night Bus Home", folderPath: nightBus),
            DuplicateSampleProject(id: 2, name: "Lowlands", folderPath: lowlands),
        ]
    }

    /// The real thresholds would need a gigabyte of fake duplication to fire, so most tests lower
    /// the card floor and keep the 1 MiB per-copy floor the app ships with.
    private let options = DuplicateSampleOptions(
        minimumCopyBytes: 1 << 20,
        minimumReclaimableBytes: 1 << 20)

    private func sample(
        _ path: String,
        bytes: Int64 = 8 << 20,
        checksum: Int? = nil
    ) -> DuplicateSampleCandidate {
        DuplicateSampleCandidate(resolvedPath: path, byteCount: bytes, checksum: checksum)
    }

    // MARK: - What is a duplicate

    @Test func theSameFileInTwoProjectFoldersIsOneGroup() throws {
        let report = DuplicateSampleFinder.find(
            samples: [
                sample("\(nightBus)/Samples/Imported/break.wav"),
                sample("\(lowlands)/Samples/Imported/break.wav"),
            ],
            projects: projects,
            options: options)

        #expect(report.fileCount == 1)
        #expect(report.projectFolderCount == 2)
        #expect(report.reclaimableBytes == 8 << 20)
        #expect(report.meetsCardThreshold)

        let group = try #require(report.groups.first)
        #expect(group.fileName == "break.wav")
        #expect(group.copyCount == 2)
        #expect(group.copies.map(\.projectName) == ["Lowlands", "Night Bus Home"])
    }

    /// Several sets reference one file, and so does one set several times. That is one file.
    @Test func severalReferencesToOneFileAreNotADuplicate() {
        let path = "\(nightBus)/Samples/Imported/break.wav"
        let report = DuplicateSampleFinder.find(
            samples: [sample(path), sample(path), sample(path)],
            projects: projects,
            options: options)

        #expect(report.groups.isEmpty)
        #expect(report.reclaimableBytes == 0)
        #expect(!report.meetsCardThreshold)
    }

    /// Principle 7: referencing a sample from a shared library is normal and is never flagged.
    @Test func aSharedLibrarySampleIsNeverADuplicate() {
        let path = "/Users/gavin/Music/Ableton/User Library/Samples/break.wav"
        let report = DuplicateSampleFinder.find(
            samples: [sample(path), sample(path)],
            projects: projects,
            options: options)

        #expect(report.groups.isEmpty)
    }

    /// The card's claim is "copied across N project folders", so two copies in one folder are
    /// wasteful but not what this card reports.
    @Test func twoCopiesInsideOneProjectAreNotCopiedAcrossFolders() {
        let report = DuplicateSampleFinder.find(
            samples: [
                sample("\(nightBus)/Samples/Imported/break.wav"),
                sample("\(nightBus)/Samples/Processed/break.wav"),
            ],
            projects: projects,
            options: options)

        #expect(report.groups.isEmpty)
    }

    @Test func oneProjectFolderCanNeverHaveDuplicates() {
        let report = DuplicateSampleFinder.find(
            samples: [sample("\(nightBus)/Samples/Imported/break.wav")],
            projects: [projects[0]],
            options: options)

        #expect(report == .empty)
    }

    // MARK: - Telling files apart

    @Test func sameNameAtADifferentSizeIsADifferentFile() {
        let report = DuplicateSampleFinder.find(
            samples: [
                sample("\(nightBus)/Samples/Imported/break.wav", bytes: 8 << 20),
                sample("\(lowlands)/Samples/Imported/break.wav", bytes: 9 << 20),
            ],
            projects: projects,
            options: options)

        #expect(report.groups.isEmpty)
    }

    /// `OriginalCrc` identifies nothing on its own (DESIGN.md §11), but two FileRefs can be
    /// compared to each other. A disagreement is enough to stay quiet.
    @Test func disagreeingChecksumsAreNotAssumedIdentical() {
        let report = DuplicateSampleFinder.find(
            samples: [
                sample("\(nightBus)/Samples/Imported/break.wav", checksum: 4211),
                sample("\(lowlands)/Samples/Imported/break.wav", checksum: 9004),
            ],
            projects: projects,
            options: options)

        #expect(report.groups.isEmpty)
    }

    @Test func matchingChecksumKeepsTheGroup() {
        let report = DuplicateSampleFinder.find(
            samples: [
                sample("\(nightBus)/Samples/Imported/break.wav", checksum: 4211),
                sample("\(lowlands)/Samples/Imported/break.wav", checksum: 4211),
            ],
            projects: projects,
            options: options)

        #expect(report.fileCount == 1)
    }

    /// Size is only known from what Live wrote into the `FileRef`; health never goes to the disk
    /// to find out (principle 5).
    @Test func aRowWithNoRecordedSizeIsSkipped() {
        let report = DuplicateSampleFinder.find(
            samples: [
                DuplicateSampleCandidate(resolvedPath: "\(nightBus)/Samples/Imported/break.wav", byteCount: nil),
                sample("\(lowlands)/Samples/Imported/break.wav"),
            ],
            projects: projects,
            options: options)

        #expect(report.groups.isEmpty)
    }

    // MARK: - Thresholds

    @Test func copiesBelowThePerFileFloorAreIgnored() {
        let report = DuplicateSampleFinder.find(
            samples: [
                sample("\(nightBus)/Samples/Imported/tick.wav", bytes: 120_000),
                sample("\(lowlands)/Samples/Imported/tick.wav", bytes: 120_000),
            ],
            projects: projects,
            options: options)

        #expect(report.groups.isEmpty)
    }

    /// A handful of copied loops is what a tidy library looks like: the groups are still readable
    /// by a review list, but the card stays away.
    @Test func tidyLibraryDoesNotClearTheCardThreshold() {
        let report = DuplicateSampleFinder.find(
            samples: [
                sample("\(nightBus)/Samples/Imported/break.wav", bytes: 4 << 20),
                sample("\(lowlands)/Samples/Imported/break.wav", bytes: 4 << 20),
            ],
            projects: projects,
            options: .default)

        #expect(report.fileCount == 1)
        #expect(report.reclaimableBytes == 4 << 20)
        #expect(!report.meetsCardThreshold)
    }

    @Test func defaultFloorsAreOneMebibyteAndOneGibibyte() {
        #expect(DuplicateSampleOptions.default.minimumCopyBytes == 1_048_576)
        #expect(DuplicateSampleOptions.default.minimumReclaimableBytes == 1_073_741_824)
    }

    // MARK: - Ordering

    @Test func biggestWinIsListedFirst() {
        let report = DuplicateSampleFinder.find(
            samples: [
                sample("\(nightBus)/Samples/Imported/vox.wav", bytes: 2 << 20),
                sample("\(lowlands)/Samples/Imported/vox.wav", bytes: 2 << 20),
                sample("\(nightBus)/Samples/Imported/stem.wav", bytes: 40 << 20),
                sample("\(lowlands)/Samples/Imported/stem.wav", bytes: 40 << 20),
            ],
            projects: projects,
            options: options)

        #expect(report.groups.map(\.fileName) == ["stem.wav", "vox.wav"])
        #expect(report.reclaimableBytes == 42 << 20)
    }

    // MARK: - From the database

    @Test func queryFindsCopiesAcrossProjectFolders() async throws {
        try await withTempDatabase { database in
            try await database.library.save(
                scan(folder: nightBus, name: "Night Bus Home", samples: [
                    ("\(nightBus)/Samples/Imported/break.wav", 8 << 20),
                    ("\(nightBus)/Samples/Imported/tick.wav", 120_000),
                ]))
            try await database.library.save(
                scan(folder: lowlands, name: "Lowlands", samples: [
                    ("\(lowlands)/Samples/Imported/break.wav", 8 << 20),
                    ("\(lowlands)/Samples/Imported/tick.wav", 120_000),
                    // Both projects reference the same library file: not a copy.
                    ("/Users/gavin/Music/Ableton/User Library/Samples/pad.wav", 30 << 20),
                ]))

            let report = try await DuplicateSampleFinder.find(in: database, options: options)

            #expect(report.groups.map(\.fileName) == ["break.wav"])
            #expect(report.reclaimableBytes == 8 << 20)
            #expect(report.groups.first?.copies.compactMap(\.projectID).sorted().count == 2)
        }
    }

    /// The folder may already be in the Bin (DESIGN.md §6.5), so its copy is not space to win.
    @Test func anArchivedProjectsCopyIsNotCounted() async throws {
        try await withTempDatabase { database in
            let shelved = "/Music/Projects/Old Thing"
            try await database.library.save(
                scan(folder: nightBus, name: "Night Bus Home", samples: [
                    ("\(nightBus)/Samples/Imported/break.wav", 8 << 20),
                ]))
            try await database.library.save(
                scan(folder: shelved, name: "Old Thing", samples: [
                    ("\(shelved)/Samples/Imported/break.wav", 8 << 20),
                ]))
            try await database.write { db in
                try db.execute(sql: "UPDATE project SET archived = 1 WHERE folder_path = ?", arguments: [shelved])
            }

            let report = try await DuplicateSampleFinder.find(in: database, options: options)

            #expect(report.groups.isEmpty)
        }
    }

    @Test func anEmptyDatabaseHasNoDuplicates() async throws {
        try await withTempDatabase { database in
            let report = try await DuplicateSampleFinder.find(in: database)
            #expect(report == .empty)
        }
    }

    private func scan(
        folder: String,
        name: String,
        samples: [(String, Int64)]
    ) -> ProjectScanInput {
        let setPath = "\(folder)/\(name).als"
        return ProjectScanInput(
            folderPath: folder,
            displayName: name,
            sets: [
                SetScanInput(
                    setFile: SetFileRecord(path: setPath),
                    samples: samples.map { path, size in
                        SampleRefRecord(
                            path: path,
                            resolvedPath: path,
                            status: .inProject,
                            originalSize: size)
                    }),
            ],
            currentSetPath: setPath)
    }
}
