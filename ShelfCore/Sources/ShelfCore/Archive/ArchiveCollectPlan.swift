import Foundation

// MARK: - Options

/// The four choices DESIGN.md §6.2 offers for collect, plus the two housekeeping rules the snapshot
/// lister already settled for the same tree.
///
/// Every one of them widens or narrows what the acceptance gate is allowed to accept, which is why
/// they travel inside the plan rather than being read again at verification time: with
/// `includesCoreLibraryAndPackSamples` off, a pack-rooted reference that does *not* resolve inside
/// staging is the option working, not a broken archive (GitHub #33).
public struct ArchiveCollectOptions: Sendable, Equatable {
    /// Default **on**, because pack content "may not exist on the next Mac" (§6.2). Off leaves
    /// pack-rooted references pointing at the pack — a deliberate hole, which `ArchiveCollector`'s
    /// gate must therefore not treat as a missing sample.
    public var includesCoreLibraryAndPackSamples: Bool

    /// Every `.als` in the project folder, not only the current set (§4.1 calls them all "sets").
    /// Off stages the current set alone.
    public var includesAllSetVersions: Bool

    /// Live's rolling auto-saves in `Backup/`. Off by default (§6.2): they are noise in a finished
    /// record and cost zip space for ever. Note that turning this *on* enlarges the archive far more
    /// than the `.als` files themselves — an old backup can reference samples the current set
    /// dropped, and those are then collected too.
    public var includesLiveBackupFolder: Bool

    /// §4.10's unused files: audio under `Samples/` that no staged set references. Included by
    /// default, as §4.10 says.
    public var leavesOutUnusedFiles: Bool

    /// Live's `.asd` analysis sidecar for a collected sample.
    ///
    /// On by default. The sidecar is a cache — Live rebuilds it — but rebuilding is not free on an
    /// archive restored years later, and the in-project samples' sidecars travel with the folder
    /// copy anyway, so leaving the collected ones behind would be inconsistent for no gain.
    public var includesAnalysisSidecars: Bool

    /// Skip names beginning with `.`, files and folders alike.
    ///
    /// On by default, the same reasoning as `SnapshotFileLister`: `.MAKID/` is another app's cache
    /// (principle 2 read from the other side) and dot-files are per-machine state. A referenced
    /// sample is never dropped by this rule — `exclusionReason` exempts referenced files — but a
    /// sample hidden *inside* a dot-folder is pruned before the plan ever sees it, and the gate then
    /// fails loudly rather than shipping an archive missing it.
    public var skipsDotEntries: Bool

    /// Names skipped wherever they appear, whatever `skipsDotEntries` says.
    public var skippedFileNames: Set<String>

    /// Where collected samples land inside the copy, project-relative.
    ///
    /// §6.2 says `Samples/Collected`. Live's own Collect All and Save uses `Samples/Imported`, so
    /// the two modes of §6.2 do not produce identical trees; the spec's name is kept deliberately so
    /// that a folder named `Collected` always means Shelf collected it.
    public var collectedFolder: String

    public init(
        includesCoreLibraryAndPackSamples: Bool = true,
        includesAllSetVersions: Bool = true,
        includesLiveBackupFolder: Bool = false,
        leavesOutUnusedFiles: Bool = false,
        includesAnalysisSidecars: Bool = true,
        skipsDotEntries: Bool = true,
        skippedFileNames: Set<String> = [".DS_Store"],
        collectedFolder: String = "Samples/Collected"
    ) {
        self.includesCoreLibraryAndPackSamples = includesCoreLibraryAndPackSamples
        self.includesAllSetVersions = includesAllSetVersions
        self.includesLiveBackupFolder = includesLiveBackupFolder
        self.leavesOutUnusedFiles = leavesOutUnusedFiles
        self.includesAnalysisSidecars = includesAnalysisSidecars
        self.skipsDotEntries = skipsDotEntries
        self.skippedFileNames = skippedFileNames
        self.collectedFolder = collectedFolder
    }
}

extension ArchiveCollectOptions {
    /// Why `path` is left out of the archive copy, or `nil` when it travels.
    ///
    /// One predicate, used twice: `ArchiveCollector` asks it which `.als` files are worth parsing,
    /// and `ArchiveCollectPlanner` asks it about every item in the listing. Two copies of this rule
    /// would be two chances to stage a set the copy does not contain.
    ///
    /// `referencedInProject` wins over everything. An archive that drops a sample one of its own
    /// sets references is broken by construction, so no option may do it — which is also why the
    /// "unused" rule below can never remove a file some staged backup still uses.
    func exclusionReason(
        forProjectRelativePath path: String,
        isDirectory: Bool,
        currentSetPath: String?,
        unusedFiles: Set<String> = [],
        referencedInProject: Set<String> = []
    ) -> ArchiveCollectPlan.Exclusion.Reason? {
        if referencedInProject.contains(path) { return nil }
        let components = path.split(separator: "/").map(String.init)

        if skipsDotEntries, components.contains(where: { $0.hasPrefix(".") }) { return .dotEntry }
        if let name = components.last, skippedFileNames.contains(name) { return .skippedName }
        if !includesLiveBackupFolder,
           components.first == ProjectLayout.backupFolderName {
            return .liveBackupFolder
        }
        if !includesAllSetVersions, !isDirectory, path != currentSetPath,
           ProjectLayout.isSetFile(URL(fileURLWithPath: path)) {
            return .olderSetVersion
        }
        if leavesOutUnusedFiles, unusedFiles.contains(path) { return .unusedFile }
        return nil
    }

    /// Whether a `.als` at this project-relative path is one of the sets the archive will contain.
    public func stagesSet(atProjectRelativePath path: String, currentSetPath: String?) -> Bool {
        exclusionReason(
            forProjectRelativePath: path,
            isDirectory: false,
            currentSetPath: currentSetPath) == nil
    }
}

// MARK: - The plan

/// Everything archive collect is going to do, decided before a single byte moves (DESIGN.md §6.2).
///
/// Separating the decision from the work buys two things. The wizard's step 2 can show the size
/// breakdown and the list of collected samples before the user commits. And the decision — which is
/// where the interesting mistakes live — is testable without a disk: `ArchiveCollectPlanner` takes a
/// file listing, the parsed sample references and an injected resolver, and returns this.
///
/// It is also the seam the gate is tested through. `sets[i].edits` says what text goes into a set
/// and `collected[j].relativePath` says where the bytes go; the two agreeing is exactly what
/// `ArchiveCollector` must prove, so a test that mutates one of them and leaves the other alone is
/// the honest way to find out whether the gate works.
public struct ArchiveCollectPlan: Sendable, Equatable {
    /// One entry of the project folder, as a project-relative, `/`-separated, precomposed path.
    public struct Item: Sendable, Equatable, Hashable {
        public enum Kind: String, Sendable, Equatable {
            case file
            case directory
            case symlink
        }

        public var path: String
        public var kind: Kind
        /// `nil` for a directory. A symlink's size is the length of its target path.
        public var size: Int64?
        /// Recorded for a symlink so the copy can write the link back verbatim rather than
        /// following it into the user's sample library.
        public var linkTarget: String?

        public init(path: String, kind: Kind, size: Int64? = nil, linkTarget: String? = nil) {
            self.path = path
            self.kind = kind
            self.size = size
            self.linkTarget = linkTarget
        }
    }

    /// Something in the project folder that the options left out, kept so step 3's size breakdown
    /// can say what the archive is *not* carrying.
    public struct Exclusion: Sendable, Equatable {
        public enum Reason: String, Sendable, Equatable {
            case liveBackupFolder
            case olderSetVersion
            case unusedFile
            case skippedName
            case dotEntry
        }

        public var path: String
        public var kind: Item.Kind
        public var size: Int64?
        public var reason: Reason

        public init(path: String, kind: Item.Kind, size: Int64? = nil, reason: Reason) {
            self.path = path
            self.kind = kind
            self.size = size
            self.reason = reason
        }
    }

    /// One sample that lives outside the project and is copied into the archive copy.
    public struct Collected: Sendable, Equatable {
        public enum Origin: String, Sendable, Equatable {
            case library
            case corePackOrLibrary
        }

        /// The original file. Read, never written, never moved (principle 1).
        public var sourcePath: String
        /// Where the copy goes, project-relative: `Samples/Collected/<name>`.
        public var relativePath: String
        /// How many `SampleRef/FileRef` elements, across all staged sets, point at this one file.
        public var referenceCount: Int
        public var origin: Origin
        public var size: Int64?

        public init(
            sourcePath: String,
            relativePath: String,
            referenceCount: Int,
            origin: Origin,
            size: Int64? = nil
        ) {
            self.sourcePath = sourcePath
            self.relativePath = relativePath
            self.referenceCount = referenceCount
            self.origin = origin
            self.size = size
        }

        /// Live's analysis cache for this sample, if the option is on and the file is there.
        /// Named `<sample>.asd`, so the extension is appended rather than replaced.
        public func analysisSidecar(_ options: ArchiveCollectOptions) -> (source: String, relativePath: String)? {
            guard options.includesAnalysisSidecars else { return nil }
            return (sourcePath + ".asd", relativePath + ".asd")
        }
    }

    /// One `SampleRef/FileRef`, named the way a person would recognise it.
    public struct Reference: Sendable, Equatable {
        /// Position in `ALSDocument.sampleRefs`: document order, before de-duplication, which is
        /// also what `ALSFileRefEdit.index` means.
        public var index: Int
        public var fileName: String?
        public var displayPath: String

        public init(index: Int, fileName: String?, displayPath: String) {
            self.index = index
            self.fileName = fileName
            self.displayPath = displayPath
        }
    }

    /// One `.als` that goes into the archive, and what collect does to it.
    public struct StagedSet: Sendable, Equatable {
        /// Project-relative path of the set, e.g. `Backup/post_ben_ufo [...].als`.
        public var path: String
        /// How many sample references the set has. The gate checks the staged copy still has
        /// exactly this many before it trusts an index to mean the same thing in both.
        public var referenceCount: Int

        /// Empty means the set is copied byte-for-byte instead of rewritten.
        ///
        /// That is not an optimisation, it is a correctness rule: `ALSFileRefSplicer` recompresses
        /// what it rewrites, and `ALSGzip` does not reproduce Live's deflate stream, so splicing a
        /// set with no edits would change every byte of the file for no reason at all.
        public var edits: [ALSFileRefEdit]

        /// References the options deliberately leave pointing outside the archive. Today the only
        /// cause is a Core Library or Pack sample with `includesCoreLibraryAndPackSamples` off, and
        /// the gate skips exactly these when it checks that everything resolves inside staging.
        public var leftOutside: [Reference]

        /// Indices of empty sample slots: a `FileRef` with no path and no relative path, which Live
        /// writes for an unfilled Drum Rack cell (§4.8). Never a missing file, never collected,
        /// never a blocker — the real library holds four of them.
        public var unspecified: [Int]

        /// References that name a file nothing can find. §6.1 blocks the archive on these.
        public var missing: [Reference]

        public init(
            path: String,
            referenceCount: Int,
            edits: [ALSFileRefEdit] = [],
            leftOutside: [Reference] = [],
            unspecified: [Int] = [],
            missing: [Reference] = []
        ) {
            self.path = path
            self.referenceCount = referenceCount
            self.edits = edits
            self.leftOutside = leftOutside
            self.unspecified = unspecified
            self.missing = missing
        }
    }

    /// The project being archived. Opened read-only from first to last step.
    public var projectFolder: URL
    /// The copy's root: a folder named like the project, inside Shelf's own staging area.
    public var stagingFolder: URL
    public var options: ArchiveCollectOptions
    /// What is copied out of the project folder, sorted by path.
    public var items: [Item]
    /// What is not, and why.
    public var excluded: [Exclusion]
    /// Samples copied in from outside the project, in first-referenced order.
    public var collected: [Collected]
    /// One per `.als` going into the archive, in listing order.
    public var sets: [StagedSet]

    public init(
        projectFolder: URL,
        stagingFolder: URL,
        options: ArchiveCollectOptions,
        items: [Item],
        excluded: [Exclusion],
        collected: [Collected],
        sets: [StagedSet]
    ) {
        self.projectFolder = projectFolder
        self.stagingFolder = stagingFolder
        self.options = options
        self.items = items
        self.excluded = excluded
        self.collected = collected
        self.sets = sets
    }
}

extension ArchiveCollectPlan {
    /// DESIGN.md §6.1: "Block if any sample is missing."
    ///
    /// "Any" is read as *any sample of any set this archive will contain*. A backup from two years
    /// ago that references a file the user has since deleted blocks nothing when `Backup/` is left
    /// out, because that set is not going in the zip; turn the option on and it does block, which is
    /// the honest answer — the archive really would open with silent clips.
    public var isArchivable: Bool { sets.allSatisfy { $0.missing.isEmpty } }

    /// One line per missing sample, naming its set, for the wizard's Check step and for the error
    /// `ArchiveCollector` throws.
    public var missingSampleDescriptions: [String] {
        sets.flatMap { set in
            set.missing.map { "\(set.path): \($0.fileName ?? $0.displayPath)" }
        }
    }

    /// Bytes already in the project folder that travel with the copy.
    public var projectBytes: Int64 {
        items.reduce(0) { $0 + ($1.kind == .file ? ($1.size ?? 0) : 0) }
    }

    /// Bytes copied in from outside it — §6.3's "library samples" and "Core Library" rows.
    public var collectedBytes: Int64 {
        collected.reduce(0) { $0 + ($1.size ?? 0) }
    }

    public var excludedBytes: Int64 {
        excluded.reduce(0) { $0 + ($1.kind == .file ? ($1.size ?? 0) : 0) }
    }

    /// Where a collected sample's copy lands, as an absolute path inside staging.
    public func stagedPath(of collected: Collected) -> URL {
        stagingFolder.appendingPathComponent(collected.relativePath)
    }
}

// MARK: - The planner

/// Turns a listing of the project folder and its parsed sample references into an
/// `ArchiveCollectPlan`.
///
/// Pure, and deliberately so: no `FileManager`, no `Date()`, and the only question it asks about the
/// file system goes through the injected `ALSSampleResolver`, whose existence check is itself
/// injectable. Every interesting decision collect makes — which sets go in, which samples are
/// copied, what each `FileRef` is rewritten to, what is deliberately left outside — is therefore
/// decided here and asserted in tests that never touch a disk.
public enum ArchiveCollectPlanner {
    /// One candidate set: where it sits in the project, and what `ALSParser` found in it.
    public struct SetInput: Sendable {
        /// Project-relative, `/`-separated. `RelativePath` inside an `.als` is relative to the
        /// project folder, not to the set, so a set in `Backup/` resolves against the same root.
        public var path: String
        /// `ALSDocument.sampleRefs`, in document order, before de-duplication.
        public var references: [ALSSampleRef]

        public init(path: String, references: [ALSSampleRef]) {
            self.path = path
            self.references = references
        }
    }

    public static func plan(
        projectFolder: URL,
        stagingFolder: URL,
        items: [ArchiveCollectPlan.Item],
        pruned: [ArchiveCollectPlan.Exclusion] = [],
        sets: [SetInput],
        currentSetPath: String?,
        resolver: ALSSampleResolver,
        options: ArchiveCollectOptions = ArchiveCollectOptions()
    ) -> ArchiveCollectPlan {
        let projectKey = PathKey.make(projectFolder)
        let stagedSets = sets.filter {
            options.stagesSet(atProjectRelativePath: $0.path, currentSetPath: currentSetPath)
        }

        // Collected names are claimed across all sets at once: two sets referencing the same library
        // file get one copy under one name, and two different files called `kick.wav` get two.
        var names = CollectedNames(
            reserving: items.lazy
                .filter { $0.path.hasPrefix(options.collectedFolder + "/") }
                .map { PathKey.lastComponent(of: $0.path) })
        var collectedBySource: [String: ArchiveCollectPlan.Collected] = [:]
        var collectedOrder: [String] = []
        var referencedInProject: Set<String> = []
        var planned: [ArchiveCollectPlan.StagedSet] = []

        for input in stagedSets {
            var staged = ArchiveCollectPlan.StagedSet(
                path: input.path, referenceCount: input.references.count)

            for (index, reference) in input.references.enumerated() {
                // One reference at a time: `resolve` de-duplicates, and an edit needs the position
                // of every `FileRef` that produced a unique file, not just the first.
                guard let resolved = resolver.resolve([reference]).samples.first else { continue }
                let named = ArchiveCollectPlan.Reference(
                    index: index,
                    fileName: reference.fileName,
                    displayPath: resolved.displayPath)

                switch resolved.location {
                case .unspecified:
                    staged.unspecified.append(index)

                case .missing:
                    staged.missing.append(named)

                case .inProject:
                    guard let resolvedPath = resolved.resolvedPath,
                          let components = PathKey.relativeComponents(
                            of: PathKey.normalise(resolvedPath), under: projectKey),
                          !components.isEmpty
                    else {
                        staged.missing.append(named)
                        continue
                    }
                    let relativePath = components.joined(separator: "/")
                    referencedInProject.insert(relativePath)
                    // Already project-relative and pointing where it resolved: leave every byte of
                    // this `FileRef` alone, absolute `Path` included. Live resolves type 3 against
                    // the project folder, so the stale absolute path costs nothing, and the fewer
                    // bytes this step rewrites the fewer ways it has to be wrong.
                    if reference.relativePathType == 3,
                       PathKey.normalise(reference.relativePath ?? "") == relativePath {
                        continue
                    }
                    // Inside the project but reached some other way — a type 6 reference whose
                    // absolute path happens to land in the folder, say. The file needs no copy, but
                    // the reference needs repointing or it will not survive the move to another Mac.
                    staged.edits.append(edit(
                        index: index, relativePath: relativePath, stagingFolder: stagingFolder))

                case .library, .corePackOrLibrary:
                    let isPack = resolved.location == .corePackOrLibrary
                    if isPack, !options.includesCoreLibraryAndPackSamples {
                        staged.leftOutside.append(named)
                        continue
                    }
                    guard let resolvedPath = resolved.resolvedPath else {
                        staged.missing.append(named)
                        continue
                    }
                    let sourceKey = PathKey.normalise(resolvedPath)
                    let relativePath: String
                    if let existing = collectedBySource[sourceKey] {
                        collectedBySource[sourceKey]?.referenceCount = existing.referenceCount + 1
                        relativePath = existing.relativePath
                    } else {
                        relativePath = options.collectedFolder + "/"
                            + names.claim(PathKey.lastComponent(of: sourceKey))
                        collectedBySource[sourceKey] = ArchiveCollectPlan.Collected(
                            sourcePath: sourceKey,
                            relativePath: relativePath,
                            referenceCount: 1,
                            origin: isPack ? .corePackOrLibrary : .library,
                            size: reference.originalFileSize)
                        collectedOrder.append(sourceKey)
                    }
                    staged.edits.append(edit(
                        index: index, relativePath: relativePath, stagingFolder: stagingFolder))
                }
            }

            planned.append(staged)
        }

        // §4.10, answered against the sets this archive will actually contain rather than against
        // the current set alone: a staged auto-backup keeps the sample it still uses.
        let unusedAudioFiles = items.lazy
            .filter { item in
                item.kind == .file
                    && item.path.hasPrefix(ProjectLayout.samplesFolderName + "/")
                    && ProjectLayout.isAudioFile(URL(fileURLWithPath: item.path))
                    && !referencedInProject.contains(item.path)
            }
            .map(\.path)
        // A dropped sample's `.asd` is Live's analysis of a file that is no longer there, so it goes
        // with it rather than being left behind as a stray.
        let unusedFiles = Set(unusedAudioFiles.flatMap { [$0, $0 + ".asd"] })

        var kept: [ArchiveCollectPlan.Item] = []
        var excluded = pruned
        for item in items {
            if let reason = options.exclusionReason(
                forProjectRelativePath: item.path,
                isDirectory: item.kind == .directory,
                currentSetPath: currentSetPath,
                unusedFiles: unusedFiles,
                referencedInProject: referencedInProject) {
                excluded.append(ArchiveCollectPlan.Exclusion(
                    path: item.path, kind: item.kind, size: item.size, reason: reason))
            } else {
                kept.append(item)
            }
        }

        return ArchiveCollectPlan(
            projectFolder: projectFolder,
            stagingFolder: stagingFolder,
            options: options,
            items: kept.sorted { $0.path < $1.path },
            excluded: excluded.sorted { $0.path < $1.path },
            collected: collectedOrder.compactMap { collectedBySource[$0] },
            sets: planned)
    }

    /// The three fields §6.2 allows, and only those: `RelativePathType` 3, the project-relative
    /// path, and the absolute path the file now has inside staging. `OriginalFileSize` and
    /// `OriginalCrc` cannot even be expressed by `ALSFileRefEdit`.
    private static func edit(
        index: Int,
        relativePath: String,
        stagingFolder: URL
    ) -> ALSFileRefEdit {
        ALSFileRefEdit(
            index: index,
            relativePathType: 3,
            relativePath: relativePath,
            path: ALSSampleResolver.join(stagingFolder, relativePath))
    }
}

// MARK: - Collision rule

/// Picks a unique file name for each collected sample.
///
/// **The rule.** A collected sample keeps its own file name, precomposed to NFC. Two samples
/// collide when their names match after precomposition *and* case folding, because the user's disk
/// is very likely APFS or HFS+ in its case-insensitive form, where `Kick.wav` and `kick.wav` are one
/// file and a second copy would silently overwrite the first — the one thing principle 3 forbids.
/// Case folding is the half that does the work: Swift's own `String` comparison is already
/// canonical-equivalence-based, so `é` written as one scalar and as `e` + U+0301 collide here
/// whatever happens, and the precomposition is about the name that gets *written* being the same
/// one however the `.als` spelled it — the rule, and the reason, of `PathKey.normalise`.
///
/// A collision is resolved by inserting ` 2`, ` 3`, … before the extension: `kick.wav`, `kick 2.wav`.
/// Live's own Collect All and Save appends a number in much the same shape, so the result looks
/// like something Live could have produced.
///
/// De-duplication happens *before* this is asked anything: the planner keys collected samples by
/// their resolved source path, so one file referenced twelve times is copied once under one name,
/// and only genuinely different files ever reach the numbering.
struct CollectedNames {
    private var claimed: Set<String> = []

    init(reserving existing: some Sequence<String>) {
        for name in existing { claimed.insert(Self.key(name)) }
    }

    mutating func claim(_ fileName: String) -> String {
        let safe = Self.sanitise(fileName)
        let stem = (safe as NSString).deletingPathExtension
        let extensionPart = (safe as NSString).pathExtension
        let suffix = extensionPart.isEmpty ? "" : ".\(extensionPart)"

        var candidate = safe
        var counter = 1
        while !claimed.insert(Self.key(candidate)).inserted {
            counter += 1
            candidate = "\(stem) \(counter)\(suffix)"
        }
        return candidate
    }

    static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The name comes out of an `.als`, which is text somebody else wrote, so it is checked by the
    /// same rules a restore applies to a manifest path (`RestoreRelativePath`). `.` and `..` are the
    /// realistic cases — a `Path` ending in `/..` yields one as its last component.
    static func sanitise(_ fileName: String) -> String {
        switch RestoreRelativePath.verdict(forComponents: [fileName]) {
        case .safe(let components): return components[0]
        case .unsafe: return "sample"
        }
    }
}
