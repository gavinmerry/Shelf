import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

/// The decisions archive collect makes, asserted without a disk anywhere near them.
///
/// Everything here runs on invented `ALSSampleRef` values and a `StubExistenceChecker`, which is the
/// whole reason the planner is a separate, pure step: the interesting mistakes in §6.2 are decisions
/// — what gets collected, what each `FileRef` is rewritten to, what is deliberately left alone — and
/// a decision that needs a project tree on disk to test is a decision nobody tests at every edge.
@Suite("Planning an archive collect")
struct ArchiveCollectPlanTests {
    private static let project = URL(fileURLWithPath: "/library/Night Bus Home")
    private static let staging = URL(fileURLWithPath: "/support/Shelf/Archive Staging/1/Night Bus Home")
    private static let userLibrary = URL(fileURLWithPath: "/user-library")
    private static let packs = URL(fileURLWithPath: "/packs")

    // MARK: - Scratch inputs

    private func resolver(existing: [String]) -> ALSSampleResolver {
        ALSSampleResolver(
            roots: ALSSampleRoots(
                projectFolder: Self.project,
                userLibrary: Self.userLibrary,
                packRoots: [Self.packs]),
            fileExistence: StubExistenceChecker(existing))
    }

    /// A reference to a file in the project's own `Samples/`, written the way Live writes it.
    private func inProject(_ relativePath: String) -> ALSSampleRef {
        ALSSampleRef(
            relativePathType: 3,
            relativePath: relativePath,
            path: "/elsewhere/Night Bus Home/\(relativePath)")
    }

    /// A User Library reference: `RelativePathType` 6, relative to the User Library root.
    private func inLibrary(_ relativePath: String) -> ALSSampleRef {
        ALSSampleRef(
            relativePathType: 6,
            relativePath: relativePath,
            path: "/some/other/mac/\(relativePath)",
            originalFileSize: 1024)
    }

    /// A Core Library or Pack reference: identified by `LivePackName`, resolved by absolute path.
    private func inPack(_ name: String) -> ALSSampleRef {
        ALSSampleRef(
            relativePathType: 5,
            relativePath: "Samples/\(name)",
            path: "/packs/Core Library/Samples/\(name)",
            livePackName: "Core Library")
    }

    private func plan(
        items: [ArchiveCollectPlan.Item] = [],
        sets: [ArchiveCollectPlanner.SetInput],
        existing: [String],
        currentSetPath: String? = "Night Bus Home.als",
        options: ArchiveCollectOptions = ArchiveCollectOptions()
    ) -> ArchiveCollectPlan {
        ArchiveCollectPlanner.plan(
            projectFolder: Self.project,
            stagingFolder: Self.staging,
            items: items,
            sets: sets,
            currentSetPath: currentSetPath,
            resolver: resolver(existing: existing),
            options: options)
    }

    private func file(_ path: String, _ size: Int64 = 10) -> ArchiveCollectPlan.Item {
        ArchiveCollectPlan.Item(path: path, kind: .file, size: size)
    }

    private func onlySet(_ references: [ALSSampleRef]) -> [ArchiveCollectPlanner.SetInput] {
        [.init(path: "Night Bus Home.als", references: references)]
    }

    // MARK: - What gets collected

    @Test("A User Library sample is collected and its reference repointed at the copy")
    func aLibrarySampleIsCollected() throws {
        let plan = plan(
            items: [file("Night Bus Home.als")],
            sets: onlySet([inLibrary("Samples/Splice/kick.wav")]),
            existing: ["/user-library/Samples/Splice/kick.wav"])

        #expect(plan.isArchivable)
        #expect(plan.collected.count == 1)
        #expect(plan.collected[0].sourcePath == "/user-library/Samples/Splice/kick.wav")
        #expect(plan.collected[0].relativePath == "Samples/Collected/kick.wav")
        #expect(plan.collected[0].origin == .library)
        #expect(plan.collected[0].referenceCount == 1)

        let edit = try #require(plan.sets[0].edits.first)
        #expect(edit.index == 0)
        #expect(edit.relativePathType == 3)
        #expect(edit.relativePath == "Samples/Collected/kick.wav")
        #expect(edit.path == "/support/Shelf/Archive Staging/1/Night Bus Home/Samples/Collected/kick.wav")
    }

    /// `OriginalFileSize` and `OriginalCrc` are left describing the original file (§6.2, §11).
    /// `ALSFileRefEdit` cannot express them at all, so what this really checks is that the planner
    /// does not reach past it for some other mechanism.
    @Test("An edit writes only the three fields §6.2 allows")
    func anEditTouchesNothingElse() throws {
        let plan = plan(
            items: [file("Night Bus Home.als")],
            sets: onlySet([inLibrary("Samples/Splice/kick.wav")]),
            existing: ["/user-library/Samples/Splice/kick.wav"])
        let edit = try #require(plan.sets[0].edits.first)

        #expect(edit.writes.map(\.field) == [.relativePathType, .relativePath, .path])
    }

    @Test("A sample referenced many times is collected once and every reference is repointed")
    func repeatedReferencesShareOneCopy() {
        let reference = inLibrary("Samples/Splice/kick.wav")
        let plan = plan(
            items: [file("Night Bus Home.als")],
            sets: onlySet([reference, reference, reference]),
            existing: ["/user-library/Samples/Splice/kick.wav"])

        #expect(plan.collected.count == 1)
        #expect(plan.collected[0].referenceCount == 3)
        #expect(plan.sets[0].edits.map(\.index) == [0, 1, 2])
        #expect(Set(plan.sets[0].edits.map(\.relativePath)) == ["Samples/Collected/kick.wav"])
    }

    @Test("Two sets referencing the same library file share one collected copy")
    func twoSetsShareOneCopy() {
        let reference = inLibrary("Samples/Splice/kick.wav")
        let plan = plan(
            items: [file("Night Bus Home.als"), file("Second Idea.als")],
            sets: [
                .init(path: "Night Bus Home.als", references: [reference]),
                .init(path: "Second Idea.als", references: [reference]),
            ],
            existing: ["/user-library/Samples/Splice/kick.wav"])

        #expect(plan.collected.count == 1)
        #expect(plan.collected[0].referenceCount == 2)
        #expect(plan.sets.map(\.edits.count) == [1, 1])
    }

    /// A reference that is already project-relative and points where it resolved is left entirely
    /// alone — not even its stale absolute `Path` is rewritten. The fewer bytes this step changes,
    /// the fewer ways it has to be wrong.
    @Test("A correct project-relative reference is not rewritten at all")
    func anInProjectReferenceIsLeftAlone() {
        let plan = plan(
            items: [file("Night Bus Home.als"), file("Samples/Processed/Crop/take.wav")],
            sets: onlySet([inProject("Samples/Processed/Crop/take.wav")]),
            existing: ["/library/Night Bus Home/Samples/Processed/Crop/take.wav"])

        #expect(plan.sets[0].edits.isEmpty)
        #expect(plan.collected.isEmpty)
        #expect(plan.isArchivable)
    }

    /// A type 6 reference whose absolute path happens to land inside the project folder. Nothing
    /// needs copying, but leaving it would mean the archive resolves on this Mac and nowhere else:
    /// the User Library root is not the project folder on the next machine.
    @Test("A reference that reaches the project folder the wrong way is repointed in place")
    func aReferenceInsideTheProjectIsRepointed() throws {
        let odd = ALSSampleRef(
            relativePathType: 6,
            relativePath: "Samples/Splice/kick.wav",
            path: "/library/Night Bus Home/Samples/Imported/kick.wav")
        let plan = plan(
            items: [file("Night Bus Home.als"), file("Samples/Imported/kick.wav")],
            sets: onlySet([odd]),
            existing: ["/library/Night Bus Home/Samples/Imported/kick.wav"])

        #expect(plan.collected.isEmpty, "the file is already inside the project; nothing to copy")
        let edit = try #require(plan.sets[0].edits.first)
        #expect(edit.relativePathType == 3)
        #expect(edit.relativePath == "Samples/Imported/kick.wav")
    }

    // MARK: - The options

    @Test("Pack samples are collected when the option is on")
    func packSamplesAreCollectedByDefault() {
        let plan = plan(
            items: [file("Night Bus Home.als")],
            sets: onlySet([inPack("clap.wav")]),
            existing: ["/packs/Core Library/Samples/clap.wav"])

        #expect(plan.options.includesCoreLibraryAndPackSamples)
        #expect(plan.collected.count == 1)
        #expect(plan.collected[0].origin == .corePackOrLibrary)
        #expect(plan.sets[0].leftOutside.isEmpty)
    }

    /// The case GitHub #33 says a blanket "zero missing" gate would wrongly abort: the reference is
    /// *meant* to go on pointing at the pack.
    @Test("Pack samples are left pointing at the pack when the option is off")
    func packSamplesAreLeftOutsideWhenTheOptionIsOff() {
        var options = ArchiveCollectOptions()
        options.includesCoreLibraryAndPackSamples = false
        let plan = plan(
            items: [file("Night Bus Home.als")],
            sets: onlySet([inPack("clap.wav")]),
            existing: ["/packs/Core Library/Samples/clap.wav"],
            options: options)

        #expect(plan.collected.isEmpty)
        #expect(plan.sets[0].edits.isEmpty)
        #expect(plan.sets[0].leftOutside.map(\.index) == [0])
        #expect(plan.sets[0].missing.isEmpty, "left outside on purpose is not a missing sample")
        #expect(plan.isArchivable)
    }

    @Test("Live's Backup folder is left out by default and goes in when asked")
    func theBackupFolderFollowsTheOption() {
        let items = [
            file("Night Bus Home.als"),
            ArchiveCollectPlan.Item(path: "Backup", kind: .directory),
            file("Backup/Night Bus Home [2026-01-01 120000].als"),
        ]
        let byDefault = plan(items: items, sets: onlySet([]), existing: [])
        #expect(byDefault.items.map(\.path) == ["Night Bus Home.als"])
        #expect(byDefault.excluded.allSatisfy { $0.reason == .liveBackupFolder })

        var options = ArchiveCollectOptions()
        options.includesLiveBackupFolder = true
        let withBackups = plan(items: items, sets: onlySet([]), existing: [], options: options)
        #expect(withBackups.items.count == 3)
        #expect(withBackups.excluded.isEmpty)
    }

    @Test("Older set versions are left out when the option is off")
    func olderVersionsFollowTheOption() {
        let items = [file("Night Bus Home.als"), file("Templates/Sketch.als")]
        #expect(plan(items: items, sets: onlySet([]), existing: []).items.count == 2)

        var options = ArchiveCollectOptions()
        options.includesAllSetVersions = false
        let plan = plan(items: items, sets: onlySet([]), existing: [], options: options)
        #expect(plan.items.map(\.path) == ["Night Bus Home.als"])
        #expect(plan.excluded.map(\.reason) == [.olderSetVersion])
    }

    /// §4.10's unused files, answered against the sets this archive will contain rather than against
    /// the current set alone. The fixture is exactly this case: its `Backup/` sets still use the
    /// stem-separated vocal the current set dropped.
    @Test("Leaving out unused files never drops a file a staged set still references")
    func unusedMeansUnusedByTheStagedSets() {
        var options = ArchiveCollectOptions()
        options.leavesOutUnusedFiles = true
        let items = [
            file("Night Bus Home.als"),
            file("Samples/Processed/Crop/used.wav"),
            file("Samples/Processed/Stems/vocal.wav"),
        ]
        let existing = [
            "/library/Night Bus Home/Samples/Processed/Crop/used.wav",
            "/library/Night Bus Home/Samples/Processed/Stems/vocal.wav",
        ]

        let currentOnly = plan(
            items: items,
            sets: onlySet([inProject("Samples/Processed/Crop/used.wav")]),
            existing: existing,
            options: options)
        #expect(currentOnly.excluded.map(\.path) == ["Samples/Processed/Stems/vocal.wav"])
        #expect(currentOnly.excluded.map(\.reason) == [.unusedFile])

        let withBackup = ArchiveCollectPlanner.plan(
            projectFolder: Self.project,
            stagingFolder: Self.staging,
            items: items,
            sets: [
                .init(path: "Night Bus Home.als",
                      references: [inProject("Samples/Processed/Crop/used.wav")]),
                .init(path: "Backup/old.als",
                      references: [inProject("Samples/Processed/Stems/vocal.wav")]),
            ],
            currentSetPath: "Night Bus Home.als",
            resolver: resolver(existing: existing),
            options: {
                var options = options
                options.includesLiveBackupFolder = true
                return options
            }())
        #expect(withBackup.excluded.isEmpty, "the staged backup still uses the vocal")
        #expect(withBackup.items.count == 3)
    }

    @Test("A sample a staged set references is never dropped by any option")
    func aReferencedSampleAlwaysTravels() {
        var options = ArchiveCollectOptions()
        options.leavesOutUnusedFiles = true
        options.skipsDotEntries = true
        let plan = plan(
            items: [file("Night Bus Home.als"), file("Samples/.hidden/kick.wav")],
            sets: onlySet([inProject("Samples/.hidden/kick.wav")]),
            existing: ["/library/Night Bus Home/Samples/.hidden/kick.wav"],
            options: options)

        #expect(plan.items.map(\.path).contains("Samples/.hidden/kick.wav"))
        #expect(plan.excluded.isEmpty)
    }

    @Test("The collected folder is the one §6.2 names, not Live's Samples/Imported")
    func theCollectedFolderIsSpelledOnce() {
        #expect(ArchiveCollectOptions().collectedFolder == "Samples/Collected")
    }

    // MARK: - Empty slots and missing files

    /// §4.8's unfilled Drum Rack cells. The real library holds four, so a gate stated as "every
    /// sample is in the project" would abort those projects outright (GitHub #33).
    @Test("An empty sample slot is neither collected nor missing")
    func anEmptySlotIsNeither() {
        let plan = plan(
            items: [file("Night Bus Home.als")],
            sets: onlySet([
                ALSSampleRef(relativePathType: 1, relativePath: "", path: ""),
                ALSSampleRef(relativePathType: nil, relativePath: nil, path: nil),
            ]),
            existing: [])

        #expect(plan.sets[0].unspecified == [0, 1])
        #expect(plan.sets[0].missing.isEmpty)
        #expect(plan.sets[0].edits.isEmpty)
        #expect(plan.collected.isEmpty)
        #expect(plan.isArchivable)
    }

    @Test("A sample that names a file nothing can find blocks the archive (§6.1)")
    func aMissingSampleBlocks() {
        let plan = plan(
            items: [file("Night Bus Home.als")],
            sets: onlySet([inLibrary("Samples/Splice/gone.wav")]),
            existing: [])

        #expect(!plan.isArchivable)
        #expect(plan.sets[0].missing.map(\.fileName) == ["gone.wav"])
        #expect(plan.missingSampleDescriptions == ["Night Bus Home.als: gone.wav"])
        #expect(plan.collected.isEmpty)
    }

    /// "Any sample is missing" is read as "any sample of any set this archive will contain". A
    /// backup referencing a file deleted two years ago is nobody's problem until it is in the zip.
    @Test("A set the options leave out cannot block the archive")
    func anExcludedSetCannotBlock() {
        let sets: [ArchiveCollectPlanner.SetInput] = [
            .init(path: "Night Bus Home.als", references: []),
            .init(path: "Backup/old.als", references: [inLibrary("Samples/Splice/gone.wav")]),
        ]
        #expect(plan(items: [file("Night Bus Home.als")], sets: sets, existing: []).isArchivable)

        var options = ArchiveCollectOptions()
        options.includesLiveBackupFolder = true
        let staged = plan(
            items: [file("Night Bus Home.als"), file("Backup/old.als")],
            sets: sets,
            existing: [],
            options: options)
        #expect(!staged.isArchivable)
        #expect(staged.missingSampleDescriptions == ["Backup/old.als: gone.wav"])
    }

    // MARK: - Sizes

    @Test("The plan can answer step 3's size breakdown")
    func theSizeBreakdownAddsUp() {
        var options = ArchiveCollectOptions()
        options.leavesOutUnusedFiles = true
        let plan = plan(
            items: [
                file("Night Bus Home.als", 400),
                file("Samples/Processed/Crop/used.wav", 1_000),
                file("Samples/Processed/Stems/spare.wav", 9_000),
            ],
            sets: onlySet([
                inProject("Samples/Processed/Crop/used.wav"),
                inLibrary("Samples/Splice/kick.wav"),
            ]),
            existing: [
                "/library/Night Bus Home/Samples/Processed/Crop/used.wav",
                "/user-library/Samples/Splice/kick.wav",
            ],
            options: options)

        #expect(plan.projectBytes == 1_400)
        #expect(plan.collectedBytes == 1_024, "the size Live recorded for the collected sample")
        #expect(plan.excludedBytes == 9_000)
    }
}

// MARK: - The collision rule

@Suite("Naming collected samples")
struct CollectedNamesTests {
    @Test("Different files with the same name are numbered, Live-style")
    func sameNameDifferentFiles() {
        var names = CollectedNames(reserving: [String]())
        #expect(names.claim("kick.wav") == "kick.wav")
        #expect(names.claim("kick.wav") == "kick 2.wav")
        #expect(names.claim("kick.wav") == "kick 3.wav")
    }

    /// The user's disk is very likely case-insensitive, so `Kick.wav` and `kick.wav` are one file
    /// there and a second copy would silently overwrite the first — the one thing principle 3
    /// forbids. The key is case-folded for that reason, not for tidiness.
    @Test("A name differing only in case counts as a collision")
    func caseInsensitiveCollision() {
        var names = CollectedNames(reserving: [String]())
        #expect(names.claim("Kick.wav") == "Kick.wav")
        #expect(names.claim("kick.wav") == "kick 2.wav")
        #expect(names.claim("KICK.WAV") == "KICK 3.WAV")
    }

    /// APFS and HFS+ compare `é` written as one scalar and as `e` + U+0301 as the same name, so two
    /// sets spelling one file name differently must not claim two slots the volume will merge.
    ///
    /// Swift's own `String` comparison is canonical-equivalence-based and would catch this on its
    /// own; the precomposition in the key is what makes the *written* name consistent, the same rule
    /// and the same reason as `PathKey.normalise`. Both halves are asserted here, because "the
    /// bytes differ but the name is one name" is the whole claim.
    @Test("A name differing only in Unicode normalisation counts as a collision")
    func normalisationInsensitiveCollision() {
        let precomposed = "caf\u{00E9}.wav"
        let decomposed = "cafe\u{0301}.wav"
        #expect(!precomposed.utf8.elementsEqual(decomposed.utf8), "different bytes on disk")

        var names = CollectedNames(reserving: [String]())
        #expect(names.claim(precomposed) == precomposed)
        let second = names.claim(decomposed)
        #expect(second == "café 2.wav")
        #expect(
            second.utf8.elementsEqual(second.precomposedStringWithCanonicalMapping.utf8),
            "the name written to disk is precomposed however the set spelled it")
    }

    @Test("A name already in the project's Collected folder is not reused")
    func existingNamesAreReserved() {
        var names = CollectedNames(reserving: ["kick.wav"])
        #expect(names.claim("kick.wav") == "kick 2.wav")
    }

    @Test("A name with no extension still numbers cleanly")
    func namesWithoutAnExtension() {
        var names = CollectedNames(reserving: [String]())
        #expect(names.claim("Icon") == "Icon")
        #expect(names.claim("Icon") == "Icon 2")
    }

    /// The name comes out of an `.als`, which is somebody else's text: a `Path` ending in `/..`
    /// yields `..` as its last component.
    @Test("A name Shelf will not write becomes a safe one")
    func unsafeNamesAreReplaced() {
        var names = CollectedNames(reserving: [String]())
        #expect(names.claim("..") == "sample")
        #expect(names.claim("") == "sample 2")
    }
}
