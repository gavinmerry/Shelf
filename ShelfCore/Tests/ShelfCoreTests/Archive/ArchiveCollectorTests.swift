import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

// MARK: - A throwaway tree

/// The real fixture project, a fake User Library and a staging area, all in a temp folder laid out
/// the way the app runs (DESIGN.md principle 2). Nothing is ever written into `fixtures/`.
private struct ArchiveTestTree {
    let root: URL

    /// The folder the project sits in, so a fingerprint covers the project and its neighbours.
    var libraryRoot: URL { root.appendingPathComponent("Library", isDirectory: true) }
    var projectFolder: URL {
        libraryRoot.appendingPathComponent("Triple Point - UKG Idea 2", isDirectory: true)
    }
    /// Stands in for `~/Music/Ableton/User Library`.
    var userLibrary: URL { root.appendingPathComponent("User Library", isDirectory: true) }
    /// Stands in for `~/Music/Ableton/Factory Packs`.
    var packRoot: URL { root.appendingPathComponent("Factory Packs", isDirectory: true) }
    /// Stands in for `~/Library/Application Support/Shelf/Archive Staging`.
    var stagingRoot: URL { root.appendingPathComponent("Archive Staging", isDirectory: true) }

    /// The ten unique `RelativePathType` 6 paths across all five of the fixture's sets. The current
    /// set uses only five of them; staging the four `Backup/*.als` pulls in all ten, so a fake User
    /// Library with five stand-ins aborts that run (fixtures/README.md, GitHub #33).
    static let spliceRelativePaths = [
        "Samples/Splice/NA_DP2SG_132_open_hat_loop_diet.wav",
        "Samples/Splice/NA_DP2SG_132_top_loop_tinz_and_needles_full.wav",
        "Samples/Splice/NA_DP2SG_135_drum_loop_full_christen.wav",
        "Samples/Splice/PLX_TPTP_128_synth_euroxpress_Emin.wav",
        "Samples/Splice/RKU_RTJ5_70_songstarter_loop_tape_watch_me_vocal_top.wav",
        "Samples/Splice/SO_UKG_140_fx_faller_synth_Gmin.wav",
        "Samples/Splice/TSP_PPNSG_135_fx_4b_shower_Dmin.wav",
        "Samples/Splice/TSP_PPNSG_135_fx_clash_lazer.wav",
        "Samples/Splice/TSP_PPSGUK_140_fx_soundclash_lazer_shot.wav",
        "Samples/Splice/TSP_S2VSG_138_synth_chord_tinkle_pad_Cmin.wav",
    ]

    /// The five the current set references.
    static let currentSetSpliceRelativePaths = [
        "Samples/Splice/NA_DP2SG_132_open_hat_loop_diet.wav",
        "Samples/Splice/PLX_TPTP_128_synth_euroxpress_Emin.wav",
        "Samples/Splice/TSP_PPNSG_135_fx_4b_shower_Dmin.wav",
        "Samples/Splice/TSP_PPNSG_135_fx_clash_lazer.wav",
        "Samples/Splice/TSP_PPSGUK_140_fx_soundclash_lazer_shot.wav",
    ]

    static let setFileName = "Triple Point - UKG Idea 2.als"

    /// `standIns` are User Library-relative paths given a stand-in file. Each gets distinct bytes so
    /// a cross-assigned copy would show up as a hash mismatch rather than passing by coincidence.
    /// The first two also get a `.asd` sidecar.
    init(standIns: [String]) throws {
        let fileManager = FileManager()
        root = fileManager.temporaryDirectory
            .appendingPathComponent("shelf-archive-tests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        try fileManager.copyItem(at: ShelfFixtures.triplePoint, to: projectFolder)
        // Git cannot store the fixture's empty `Ableton Project Info/`, so the copy gets a real one
        // and the walk has an empty directory to carry.
        try fileManager.createDirectory(
            at: projectFolder.appendingPathComponent(
                ProjectLayout.projectInfoFolderName, isDirectory: true),
            withIntermediateDirectories: true)

        for (index, relativePath) in standIns.enumerated() {
            let url = userLibrary.appendingPathComponent(relativePath)
            try fileManager.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("stand-in \(index) for \(relativePath)".utf8).write(to: url)
            if index < 2 {
                try Data("asd \(index)".utf8).write(to: URL(fileURLWithPath: url.path + ".asd"))
            }
        }
    }

    func remove() {
        try? FileManager().removeItem(at: root)
    }

    /// A fresh staging folder, outside the project and outside any destination (principle 2).
    func stagingFolder(id: UUID = UUID()) -> URL {
        ArchiveCollector.stagingFolder(
            forProjectNamed: projectFolder.lastPathComponent, in: stagingRoot, id: id)
    }

    /// Reports a file as present only when it exists *and* sits inside this tree. Without it the
    /// fixture's absolute `/Users/gavinmerry/…` sample paths resolve on the developer's Mac and
    /// there is nothing left to collect (fixtures/README.md).
    var existenceChecker: RootScopedExistenceChecker {
        RootScopedExistenceChecker([root, root.resolvingSymlinksInPath()])
    }

    func collector(
        _ options: ArchiveCollectOptions = ArchiveCollectOptions(),
        copyBytes: @escaping ArchiveCollector.Copier = ObjectStore.streamCopy
    ) -> ArchiveCollector {
        ArchiveCollector(
            options: options,
            userLibraryRoot: userLibrary,
            packRoots: [packRoot],
            fileExistence: existenceChecker,
            copyBytes: copyBytes)
    }

    /// The two trees that must not move: the project, and the sample library it reads from.
    func fingerprints() throws -> [TreeFingerprint] {
        [try TreeFingerprint.read(libraryRoot), try TreeFingerprint.read(userLibrary)]
    }
}

private func withArchiveTestTree<T>(
    standIns: [String] = ArchiveTestTree.currentSetSpliceRelativePaths,
    _ body: (ArchiveTestTree) throws -> T
) throws -> T {
    let tree = try ArchiveTestTree(standIns: standIns)
    defer { tree.remove() }
    return try body(tree)
}

/// Resolves a staged set by the **project-relative route only**: the absolute `Path` is blanked and
/// there is no User Library root, so nothing can resolve except through the staging folder.
///
/// This is the shape of the trap in GitHub #33, written out where a test can see it. Collect writes
/// a staging-absolute `Path`, which really does exist, so an ordinary resolve answers "all found"
/// even when every `RelativePath` is wrong — and the archive then has no resolvable samples at all
/// on the next Mac.
private func resolveByRelativeRouteOnly(
    _ document: ALSDocument,
    staging: URL
) -> ALSSampleResolution {
    let blanked = document.sampleRefs.map { reference -> ALSSampleRef in
        var copy = reference
        copy.path = nil
        return copy
    }
    return ALSSampleResolver(
        roots: ALSSampleRoots(projectFolder: staging, userLibrary: nil, packRoots: []),
        fileExistence: FileManagerExistenceChecker()
    ).resolve(blanked)
}

// MARK: - Synthetic projects

/// A hand-built project, for the cases the fixture cannot cover: a Core Library sample and an
/// unfilled Drum Rack cell. Written as plain XML, which `ALSParser` and `ALSFileRefSplicer` both
/// handle, so the expected bytes are readable in the test.
private struct SyntheticProject {
    let folder: URL
    static let setFileName = "Synthetic.als"

    init(in parent: URL, sampleRefs: String) throws {
        let fileManager = FileManager()
        folder = parent.appendingPathComponent("Synthetic", isDirectory: true)
        try fileManager.createDirectory(
            at: folder.appendingPathComponent(ProjectLayout.projectInfoFolderName, isDirectory: true),
            withIntermediateDirectories: true)
        try fileManager.createDirectory(
            at: folder.appendingPathComponent("Samples/Processed", isDirectory: true),
            withIntermediateDirectories: true)
        try Data("own sample".utf8).write(
            to: folder.appendingPathComponent("Samples/Processed/own.wav"))
        try Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <Ableton MajorVersion="5" MinorVersion="12.0_12402" Creator="Ableton Live 12.4.17">
            \t<LiveSet>
            \(sampleRefs)
            \t</LiveSet>
            </Ableton>
            """.utf8).write(to: folder.appendingPathComponent(Self.setFileName))
    }

    static func sampleRef(
        relativePathType: Int,
        relativePath: String,
        path: String,
        livePackName: String = ""
    ) -> String {
        """
        \t\t<SampleRef>
        \t\t\t<FileRef>
        \t\t\t\t<RelativePathType Value="\(relativePathType)" />
        \t\t\t\t<RelativePath Value="\(relativePath)" />
        \t\t\t\t<Path Value="\(path)" />
        \t\t\t\t<Type Value="1" />
        \t\t\t\t<LivePackName Value="\(livePackName)" />
        \t\t\t\t<OriginalFileSize Value="10" />
        \t\t\t\t<OriginalCrc Value="40953" />
        \t\t\t</FileRef>
        \t\t</SampleRef>
        """
    }

    /// What Live writes for an unfilled Drum Rack cell: a `FileRef` naming no file at all.
    static let emptyDrumCell = """
        \t\t<SampleRef>
        \t\t\t<FileRef>
        \t\t\t\t<RelativePathType Value="1" />
        \t\t\t\t<RelativePath Value="" />
        \t\t\t\t<Path Value="" />
        \t\t\t\t<OriginalFileSize Value="0" />
        \t\t\t\t<OriginalCrc Value="0" />
        \t\t\t</FileRef>
        \t\t</SampleRef>
        """
}

// MARK: - Tests

@Suite("Collecting a project into a staging folder")
struct ArchiveCollectorTests {
    // MARK: The fixture

    @Test("The fixture collects into staging and resolves by its relative paths alone")
    func theFixtureCollects() throws {
        try withArchiveTestTree { tree in
            let collector = tree.collector()
            let staging = tree.stagingFolder()
            let plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: staging)

            #expect(plan.sets.map(\.path) == [ArchiveTestTree.setFileName])
            #expect(plan.sets[0].referenceCount == 12)
            #expect(plan.sets[0].edits.count == 7, "the seven RelativePathType 6 references")
            #expect(plan.sets[0].missing.isEmpty)
            #expect(plan.collected.count == 5, "pointing at five unique User Library files")
            #expect(plan.collected.allSatisfy { $0.origin == .library })
            #expect(plan.isArchivable)
            // Live's auto-backups are out by default: the folder and its four sets.
            #expect(plan.excluded.filter { $0.reason == .liveBackupFolder }.count == 5)
            // Another app's dot-folder is pruned by the walk, never descended into (principle 2).
            #expect(plan.excluded.contains { $0.reason == .dotEntry && $0.path == ".MAKID" })

            let report = try collector.collect(plan)

            #expect(report.setsVerified == [ArchiveTestTree.setFileName])
            #expect(report.setsRewritten == [ArchiveTestTree.setFileName])
            #expect(report.samplesCollected == 5)
            #expect(report.sidecarsCollected == 2, "the two stand-ins given a .asd")
            #expect(report.leftOutside == 0)

            let fileManager = FileManager()
            for collected in plan.collected {
                #expect(
                    fileManager.fileExists(atPath: plan.stagedPath(of: collected).path),
                    "\(collected.relativePath) is not in the archive copy")
            }
            #expect(!fileManager.fileExists(
                atPath: staging.appendingPathComponent(ProjectLayout.backupFolderName).path))
            #expect(!fileManager.fileExists(atPath: staging.appendingPathComponent(".MAKID").path))

            // Every reference now reads back as project-relative, at the path the plan wrote.
            let staged = try ALSParser.parse(
                fileURL: staging.appendingPathComponent(ArchiveTestTree.setFileName))
            for edit in plan.sets[0].edits {
                #expect(staged.sampleRefs[edit.index].relativePathType == 3)
                #expect(staged.sampleRefs[edit.index].relativePath == edit.relativePath)
                #expect(staged.sampleRefs[edit.index].relativePath?
                    .hasPrefix("Samples/Collected/") == true)
            }

            // The gate's own question, asked again here so the test fails for the right reason.
            let resolution = resolveByRelativeRouteOnly(staged, staging: staging)
            #expect(resolution.missingCount == 0)
            #expect(resolution.uniqueCount == 10, "five Crop files and five collected ones")
            #expect(resolution.samples(in: .inProject).count == 10)

            // §6.2 and §11: the two fields describing the original file are not touched.
            let original = try ALSParser.parse(
                fileURL: tree.projectFolder.appendingPathComponent(ArchiveTestTree.setFileName))
            #expect(staged.sampleRefs.map(\.originalFileSize)
                == original.sampleRefs.map(\.originalFileSize))
            #expect(staged.sampleRefs.map(\.originalCrc) == original.sampleRefs.map(\.originalCrc))
            #expect(staged.tempo == original.tempo)
            #expect(staged.plugins == original.plugins)
            #expect(staged.tracks == original.tracks)

            // The stand-ins are not the sizes Live recorded, which is reported and not fatal; the
            // five real Crop samples are, which is what makes this more than a tautology.
            #expect(!report.sizeMismatches.isEmpty)
            #expect(report.sizeMismatches.allSatisfy {
                $0.relativePath.hasPrefix("Samples/Collected/")
            })
        }
    }

    /// Principle 1, measured rather than asserted: a fingerprint of the project folder and of the
    /// fake sample library before and after a complete collect, down to every byte and timestamp.
    @Test("Neither the project nor the sample library is touched")
    func theOriginalsAreUntouched() throws {
        try withArchiveTestTree { tree in
            let before = try tree.fingerprints()

            let collector = tree.collector()
            let report = try collector.collect(try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder()))
            #expect(report.filesCopied > 0, "a read-only assertion must not pass by doing no work")
            #expect(report.samplesCollected == 5)

            for (index, after) in try tree.fingerprints().enumerated() {
                #expect(after.differences(from: before[index]).isEmpty)
            }
        }
    }

    // MARK: The gate

    /// **The test this unit exists for.** The plan is tampered with so one reference is rewritten to
    /// a `RelativePath` that names nothing, while its absolute `Path` still points at the collected
    /// file. `ALSFileRefSplicer`'s gate is satisfied — it wrote exactly what it was told — and an
    /// ordinary resolve is satisfied too, through the absolute path. Only the relative-route check
    /// sees that the archive is broken.
    @Test("A RelativePath that names nothing is caught, even though the absolute Path resolves")
    func aWrongRelativePathIsCaught() throws {
        try withArchiveTestTree { tree in
            let collector = tree.collector()
            let staging = tree.stagingFolder()
            var plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: staging)
            let victim = plan.sets[0].edits[0].index
            plan.sets[0].edits[0].relativePath = "Samples/Collected/not the file.wav"

            let thrown = #expect(throws: ArchiveCollectError.self) { try collector.collect(plan) }
            guard case .relativeRouteFailed(let set, let index, let relativePath, _) =
                try #require(thrown)
            else {
                Issue.record("expected the relative route to fail, got \(String(describing: thrown))")
                return
            }
            #expect(set == ArchiveTestTree.setFileName)
            #expect(index == victim)
            #expect(relativePath == "Samples/Collected/not the file.wav")

            // Why the obvious gate would have passed this archive: the set is on disk, and resolved
            // the ordinary way — absolute `Path` included — nothing is missing and everything is
            // "in project". That is the failure the relative-only resolve exists to catch.
            let staged = try ALSParser.parse(
                fileURL: staging.appendingPathComponent(ArchiveTestTree.setFileName))
            let flattering = ALSSampleResolver(
                roots: ALSSampleRoots(projectFolder: staging, userLibrary: tree.userLibrary),
                fileExistence: FileManagerExistenceChecker()
            ).resolve(staged)
            #expect(flattering.missingCount == 0, "the trap in GitHub #33, reproduced")
            #expect(flattering.samples(in: .inProject).count == flattering.uniqueCount)

            // And the gate's question, which gets the right answer.
            #expect(resolveByRelativeRouteOnly(staged, staging: staging).missingCount == 1)
        }
    }

    @Test("An edit that is dropped entirely is caught")
    func aMissingEditIsCaught() throws {
        try withArchiveTestTree { tree in
            let collector = tree.collector()
            var plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder())
            // The sample is still collected, so its bytes are in staging and its absolute `Path`
            // would resolve — but the set goes in still pointing at the User Library.
            plan.sets[0].edits.removeFirst()

            let thrown = #expect(throws: ArchiveCollectError.self) { try collector.collect(plan) }
            guard case .relativeRouteFailed = try #require(thrown) else {
                Issue.record("expected the relative route to fail, got \(String(describing: thrown))")
                return
            }
        }
    }

    // MARK: What the gate must not reject

    /// GitHub #33: with the option off the reference is *meant* to go on pointing at the pack, so a
    /// blanket "zero missing samples inside staging" would abort the archive the option allows.
    @Test("A pack sample left outside on purpose does not fail the gate")
    func aPackSampleLeftOutsidePasses() throws {
        try withArchiveTestTree(standIns: []) { tree in
            let fileManager = FileManager()
            let pack = tree.packRoot.appendingPathComponent("Core Library/Samples/clap.wav")
            try fileManager.createDirectory(
                at: pack.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("clap".utf8).write(to: pack)

            let project = try SyntheticProject(
                in: tree.libraryRoot,
                sampleRefs: [
                    SyntheticProject.sampleRef(
                        relativePathType: 3,
                        relativePath: "Samples/Processed/own.wav",
                        path: "/some/other/mac/Samples/Processed/own.wav"),
                    SyntheticProject.sampleRef(
                        relativePathType: 5,
                        relativePath: "Samples/clap.wav",
                        path: pack.path,
                        livePackName: "Core Library"),
                ].joined(separator: "\n"))

            var options = ArchiveCollectOptions()
            options.includesCoreLibraryAndPackSamples = false
            let collector = tree.collector(options)
            let staging = tree.stagingFolder()
            let plan = try collector.plan(projectFolder: project.folder, stagingFolder: staging)

            #expect(plan.collected.isEmpty)
            #expect(plan.sets[0].leftOutside.map(\.index) == [1])
            #expect(plan.sets[0].missing.isEmpty)
            #expect(plan.sets[0].edits.isEmpty)

            let report = try collector.collect(plan)
            #expect(report.setsVerified == [SyntheticProject.setFileName])
            #expect(report.leftOutside == 1)
            // No edits, so the set is copied byte-for-byte rather than recompressed.
            #expect(report.setsRewritten.isEmpty)
            #expect(try Data(contentsOf: staging.appendingPathComponent(
                SyntheticProject.setFileName))
                == (try Data(contentsOf: project.folder.appendingPathComponent(
                    SyntheticProject.setFileName))))
        }
    }

    @Test("The same pack sample is collected when the option is on")
    func aPackSampleIsCollectedWhenAsked() throws {
        try withArchiveTestTree(standIns: []) { tree in
            let fileManager = FileManager()
            let pack = tree.packRoot.appendingPathComponent("Core Library/Samples/clap.wav")
            try fileManager.createDirectory(
                at: pack.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("clap".utf8).write(to: pack)

            let project = try SyntheticProject(
                in: tree.libraryRoot,
                sampleRefs: SyntheticProject.sampleRef(
                    relativePathType: 5,
                    relativePath: "Samples/clap.wav",
                    path: pack.path,
                    livePackName: "Core Library"))

            let collector = tree.collector()
            let staging = tree.stagingFolder()
            let plan = try collector.plan(projectFolder: project.folder, stagingFolder: staging)

            #expect(plan.collected.map(\.relativePath) == ["Samples/Collected/clap.wav"])
            #expect(plan.collected[0].origin == .corePackOrLibrary)
            #expect(plan.sets[0].leftOutside.isEmpty)

            let report = try collector.collect(plan)
            #expect(report.samplesCollected == 1)
            #expect(report.setsVerified == [SyntheticProject.setFileName])
            #expect(fileManager.fileExists(
                atPath: staging.appendingPathComponent("Samples/Collected/clap.wav").path))
        }
    }

    /// §4.8: the real library holds four of these. A gate stated as "every sample is in the project"
    /// would abort any project with an unfilled DrumCell (GitHub #33).
    @Test("An unfilled Drum Rack cell does not fail the gate")
    func anEmptyDrumCellPasses() throws {
        try withArchiveTestTree(standIns: []) { tree in
            let project = try SyntheticProject(
                in: tree.libraryRoot,
                sampleRefs: [
                    SyntheticProject.sampleRef(
                        relativePathType: 3,
                        relativePath: "Samples/Processed/own.wav",
                        path: "/some/other/mac/Samples/Processed/own.wav"),
                    SyntheticProject.emptyDrumCell,
                ].joined(separator: "\n"))

            let collector = tree.collector()
            let staging = tree.stagingFolder()
            let plan = try collector.plan(projectFolder: project.folder, stagingFolder: staging)

            #expect(plan.sets[0].unspecified == [1])
            #expect(plan.sets[0].missing.isEmpty)
            #expect(plan.sets[0].edits.isEmpty)
            #expect(plan.isArchivable)

            #expect(try collector.collect(plan).setsVerified == [SyntheticProject.setFileName])
        }
    }

    // MARK: Blockers and refusals

    /// §6.1: "Block if any sample is missing." Checked before anything is created, so a refused
    /// archive leaves no half-built staging folder behind.
    @Test("A missing sample blocks the archive and creates nothing")
    func aMissingSampleBlocks() throws {
        try withArchiveTestTree(
            standIns: Array(ArchiveTestTree.currentSetSpliceRelativePaths.dropLast())
        ) { tree in
            let collector = tree.collector()
            let staging = tree.stagingFolder()
            let plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: staging)

            #expect(!plan.isArchivable)
            #expect(plan.missingSampleDescriptions.count == 1)

            #expect(throws: ArchiveCollectError.samplesMissing(plan.missingSampleDescriptions)) {
                try collector.collect(plan)
            }
            #expect(!FileManager().fileExists(atPath: staging.path))
        }
    }

    /// fixtures/README.md and GitHub #33: the four `Backup/*.als` reference ten unique User Library
    /// samples, not the five the current set uses.
    @Test("Staging Live's backups collects all ten of the fixture's library samples")
    func stagingTheBackupsCollectsTen() throws {
        try withArchiveTestTree(standIns: ArchiveTestTree.spliceRelativePaths) { tree in
            var options = ArchiveCollectOptions()
            options.includesLiveBackupFolder = true
            let collector = tree.collector(options)
            let plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder())

            #expect(plan.sets.count == 5)
            #expect(plan.collected.count == 10)
            #expect(plan.isArchivable)

            let report = try collector.collect(plan)
            #expect(report.setsVerified.count == 5)
            #expect(report.setsRewritten.count == 5)
            #expect(report.samplesCollected == 10)
        }
    }

    @Test("Staging the backups with only the current set's five stand-ins is blocked")
    func stagingTheBackupsWithFiveStandInsIsBlocked() throws {
        try withArchiveTestTree { tree in
            var options = ArchiveCollectOptions()
            options.includesLiveBackupFolder = true
            let collector = tree.collector(options)
            let plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder())

            #expect(!plan.isArchivable)
            #expect(throws: ArchiveCollectError.self) { try collector.collect(plan) }
        }
    }

    /// §4.10, answered against the sets going into this archive. The fixture is the awkward case:
    /// the stem-separated vocal is unused by the current set but still used by two of the backups.
    @Test("An unused sample is left out, unless a staged backup still uses it")
    func unusedFilesFollowTheStagedSets() throws {
        let vocal = "Samples/Processed/Stems/\(ShelfFixtures.unusedStemSampleName)"
        try withArchiveTestTree(standIns: ArchiveTestTree.spliceRelativePaths) { tree in
            var options = ArchiveCollectOptions()
            options.leavesOutUnusedFiles = true
            let currentOnly = try tree.collector(options).plan(
                projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder())
            #expect(currentOnly.excluded.filter { $0.reason == .unusedFile }.map(\.path)
                == [vocal, vocal + ".asd"], "the sample and Live's analysis of it travel together")

            options.includesLiveBackupFolder = true
            let withBackups = try tree.collector(options).plan(
                projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder())
            #expect(withBackups.excluded.contains { $0.reason == .unusedFile } == false)
            #expect(withBackups.items.contains { $0.path == vocal })
        }
    }

    @Test("Only the current set goes in when all set versions are turned off")
    func onlyTheCurrentSetWhenAskedFor() throws {
        try withArchiveTestTree { tree in
            var options = ArchiveCollectOptions()
            options.includesAllSetVersions = false
            let collector = tree.collector(options)
            let plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder())

            #expect(plan.sets.map(\.path) == [ArchiveTestTree.setFileName])
            #expect(try collector.collect(plan).setsVerified == [ArchiveTestTree.setFileName])
        }
    }

    /// Principle 4: the only check that a volume which accepted a write actually kept it.
    @Test("A copy whose bytes did not land is caught")
    func aCorruptedCopyIsCaught() throws {
        try withArchiveTestTree { tree in
            let saboteur: ArchiveCollector.Copier = { source, destination in
                var bytes = try Data(contentsOf: source)
                bytes.append(0x2A)
                try bytes.write(to: destination)
                return Int64(bytes.count)
            }
            let collector = tree.collector(copyBytes: saboteur)
            let plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder())

            let thrown = #expect(throws: ArchiveCollectError.self) { try collector.collect(plan) }
            guard case .copyVerificationFailed = try #require(thrown) else {
                Issue.record("expected a verification failure, got \(String(describing: thrown))")
                return
            }
        }
    }

    /// Principle 2: Shelf never writes its own data into a project folder.
    @Test("Staging inside the project is refused")
    func stagingInsideTheProjectIsRefused() throws {
        try withArchiveTestTree { tree in
            let collector = tree.collector()
            let inside = tree.projectFolder.appendingPathComponent("Staging", isDirectory: true)
            var plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder())
            plan.stagingFolder = inside

            let thrown = #expect(throws: ArchiveCollectError.self) { try collector.collect(plan) }
            guard case .stagingInsideProject = try #require(thrown) else {
                Issue.record("expected the staging folder to be refused, got \(String(describing: thrown))")
                return
            }
            #expect(!FileManager().fileExists(atPath: inside.path))
        }
    }

    /// Principle 3: nothing is overwritten. The staging folder is created with
    /// `withIntermediateDirectories: false`, so "already there" arrives as a failure rather than as
    /// silent reuse — there is no existence test to race.
    @Test("Collecting twice into one staging folder is refused rather than merged")
    func stagingIsNeverReused() throws {
        try withArchiveTestTree { tree in
            let collector = tree.collector()
            let staging = tree.stagingFolder()
            let plan = try collector.plan(
                projectFolder: tree.projectFolder, stagingFolder: staging)

            #expect(try collector.collect(plan).setsVerified.count == 1)

            let thrown = #expect(throws: ArchiveCollectError.self) { try collector.collect(plan) }
            guard case .stagingFolderNotCreated = try #require(thrown) else {
                Issue.record("expected the second run to be refused, got \(String(describing: thrown))")
                return
            }
        }
    }

    @Test("Two different staging folders of one project do not collide")
    func stagingFoldersAreUnique() throws {
        try withArchiveTestTree { tree in
            let collector = tree.collector()
            for _ in 0..<2 {
                let plan = try collector.plan(
                    projectFolder: tree.projectFolder, stagingFolder: tree.stagingFolder())
                #expect(try collector.collect(plan).samplesCollected == 5)
            }
        }
    }

    @Test("Shelf's staging area is inside its own Application Support folder, not a project")
    func stagingLivesInApplicationSupport() throws {
        let root = try ArchiveCollector.defaultStagingRoot()
        #expect(root.pathComponents.contains(AppInfo.storageDirectoryName))
        #expect(root.lastPathComponent == "Archive Staging")
        #expect(ArchiveCollector
            .stagingFolder(forProjectNamed: "Night Bus Home", in: root)
            .lastPathComponent == "Night Bus Home")
    }
}
