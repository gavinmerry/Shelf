import Foundation

public enum ArchiveCollectError: Error, Equatable, Sendable {
    case projectFolderMissing(path: String)
    /// Staging inside the project would write Shelf's data into a project folder (principle 2); the
    /// project inside staging would make the copy copy itself.
    case stagingInsideProject(staging: String, project: String)
    case projectInsideStaging(project: String, staging: String)
    case stagingFolderNotCreated(path: String, underlying: String)
    /// §6.1: "Block if any sample is missing." One line per missing sample, naming its set.
    case samplesMissing([String])
    /// The plan stages a set the copy does not contain, so the gate would have nothing to re-parse.
    case setNotCopied(path: String)
    /// Two edits for one `FileRef`, or an edit for a reference the plan also says it left outside.
    case contradictoryPlan(set: String, index: Int, detail: String)
    /// A path built from `.als` text failed `RestoreRelativePath`'s rules.
    case unsafeRelativePath(String)
    case sourceUnreadable(path: String)
    /// Principle 4: the bytes that landed are not the bytes that were read.
    case copyVerificationFailed(path: String, expected: String, actual: String)

    // MARK: The gate

    /// **The one that matters.** A sample reference does not resolve by the project-relative route
    /// inside staging, so the archive would open with that clip silent on any other Mac — even
    /// though the absolute `Path` collect wrote makes it look fine on this one.
    case relativeRouteFailed(set: String, index: Int, relativePath: String?, fileName: String?)
    /// A reference collect repointed does not read back as `RelativePathType` 3.
    case notProjectRelative(set: String, index: Int, relativePathType: Int?)
    /// It reads back as type 3, but not at the path the plan said it wrote.
    case relativePathNotAsPlanned(set: String, index: Int, expected: String, actual: String?)
    /// The staged set no longer has the sample references the plan counted, so an index does not
    /// mean the same thing in the plan and in the copy.
    case referenceCountChanged(set: String, planned: Int, found: Int)
    /// The set writes its sample paths in Live 10/11's nested `PathElement` form, which the
    /// splicer cannot rewrite without re-serialising the `FileRef` — exactly what "keep every
    /// other byte identical" rules out (GitHub #41).
    ///
    /// Caught before any rewriting starts, so the wizard can say *why* rather than reporting a
    /// missing field from deep inside the splice.
    case setSavedByAnOlderLive(set: String, referenceCount: Int)
}

extension ArchiveCollectError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .projectFolderMissing(let path):
            return "There is no project folder at \(path)."
        case .stagingInsideProject(let staging, let project):
            return "The staging folder \(staging) is inside the project \(project)."
        case .projectInsideStaging(let project, let staging):
            return "The project \(project) is inside the staging folder \(staging)."
        case .stagingFolderNotCreated(let path, let underlying):
            return "The staging folder \(path) could not be created: \(underlying)."
        case .samplesMissing(let descriptions):
            return """
                \(descriptions.count) sample\(descriptions.count == 1 ? "" : "s") cannot be found, \
                so there is nothing to collect for \(descriptions.count == 1 ? "it" : "them"): \
                \(descriptions.joined(separator: ", ")).
                """
        case .setNotCopied(let path):
            return "The plan rewrites \(path), which it does not copy into the archive."
        case .contradictoryPlan(let set, let index, let detail):
            return "The plan contradicts itself about sample reference \(index) of \(set): \(detail)."
        case .unsafeRelativePath(let path):
            return "Shelf will not write a file at \(path)."
        case .sourceUnreadable(let path):
            return "\(path) could not be read."
        case .copyVerificationFailed(let path, let expected, let actual):
            return """
                The copy at \(path) hashes to \(actual.prefix(12)), not the \(expected.prefix(12)) \
                of the file it was copied from.
                """
        case .relativeRouteFailed(let set, let index, let relativePath, let fileName):
            return """
                \(fileName ?? "Sample reference \(index)") in \(set) does not resolve inside the \
                archive by its project-relative path (\(relativePath ?? "none")). The archive would \
                open with that clip silent on another Mac.
                """
        case .notProjectRelative(let set, let index, let relativePathType):
            return """
                Sample reference \(index) of \(set) reads back with RelativePathType \
                \(relativePathType.map(String.init) ?? "(absent)") after the rewrite, not 3.
                """
        case .relativePathNotAsPlanned(let set, let index, let expected, let actual):
            return """
                Sample reference \(index) of \(set) reads back with RelativePath \
                "\(actual ?? "(absent)")", but collect wrote "\(expected)".
                """
        case .referenceCountChanged(let set, let planned, let found):
            return """
                \(set) has \(found) sample references in the archive copy and had \(planned) when \
                the plan was made.
                """
        case .setSavedByAnOlderLive(let set, let referenceCount):
            // Phrased for the person running the wizard: what is true, and what to do instead.
            return """
                \(set) was saved by an older version of Live, which writes sample paths in a form \
                Shelf cannot rewrite (\(referenceCount) \
                reference\(referenceCount == 1 ? "" : "s")). Open the set in Live and use File → \
                Collect All and Save, then archive it with “I'll do Collect All and Save in Live”.
                """
        }
    }
}

/// What collect did, for the wizard's step 2 and step 3 size breakdown (DESIGN.md §6.2, §6.3).
public struct ArchiveCollectReport: Sendable, Equatable {
    /// A reference whose collected file is not the size Live recorded in `OriginalFileSize`.
    ///
    /// Reported, never fatal. A correct collect copies the very file the reference resolved to, so
    /// the sizes should agree — but the field describes the file *as Live last saw it*, and a Splice
    /// sample the user re-downloaded would make a stale one block an archive that is perfectly
    /// fine. So this is shown, not enforced. It is the only signal available for a repoint that
    /// resolves to the wrong file of the right name, which the resolve check below cannot see.
    /// `Hashable` so a list can be drawn from it: two staged set versions can both reference the
    /// same collected file, so the relative path alone does not identify a row.
    public struct SizeMismatch: Sendable, Equatable, Hashable {
        public var set: String
        public var index: Int
        public var relativePath: String
        public var recorded: Int64
        public var found: Int64

        /// Public so the app can build one: the wizard's step 2 lists these (GitHub #43), and the
        /// wording that does it is tested without running a collect.
        public init(
            set: String,
            index: Int,
            relativePath: String,
            recorded: Int64,
            found: Int64
        ) {
            self.set = set
            self.index = index
            self.relativePath = relativePath
            self.recorded = recorded
            self.found = found
        }
    }

    /// The folder the archive copy is in. It did not exist before this run.
    public var stagingFolder: URL
    public var directoriesCreated: Int
    public var filesCopied: Int
    public var symlinksCopied: Int
    /// Bytes copied out of the project folder.
    public var projectBytes: Int64
    public var samplesCollected: Int
    /// Bytes copied in from outside the project.
    public var collectedBytes: Int64
    public var sidecarsCollected: Int
    /// Sets whose `FileRef` values were rewritten. The rest were copied byte-for-byte.
    public var setsRewritten: [String]
    /// Sets that passed the gate: every reference resolves inside staging by its relative path.
    public var setsVerified: [String]
    /// References the options deliberately left pointing outside the archive.
    public var leftOutside: Int
    public var sizeMismatches: [SizeMismatch]

    public var bytesTotal: Int64 { projectBytes + collectedBytes }
}

/// Copies a project into a staging folder, collects every sample from outside it, repoints the
/// copied sets, and proves the result resolves (DESIGN.md §6.2, GitHub #33).
///
/// **The originals are never touched.** The project folder and the sample library are opened for
/// reading and nothing else, start to finish (principle 1); `ArchiveCollectorTests` takes a
/// `TreeFingerprint` of both before and after and asserts not one byte or timestamp moved.
///
/// **Nothing is overwritten.** The staging folder is created with `withIntermediateDirectories:
/// false` under a fresh UUID, so there is no existence test to race, and every file inside lands at
/// a path this run created a moment earlier (principle 3).
///
/// **Every copy is verified.** The source is hashed, the copy is hashed, and they must agree before
/// the file counts (principle 4). That reads each file twice over, which is the price of finding out
/// now rather than when the user needs the archive. `copyBytes` is injectable for the same reason
/// `ObjectStore`'s is: a closed write path gives a test no way to corrupt bytes in flight, which
/// would leave the verification step decoration that could be deleted with every test still green.
///
/// ## The gate, and the trap inside it
///
/// `ALSSampleResolver.candidatePaths` offers the absolute `Path` as a last resort, and collect
/// writes a *staging-absolute* `Path`. So a set whose `RelativePath` collect got wrong — or never
/// wrote — still resolves on this Mac, through an absolute path that really does exist, and comes
/// back `.inProject` with nothing missing. The archive then has zero resolvable samples the moment
/// it is opened anywhere else, and nothing said a word.
///
/// So `verify` resolves each staged set **with the absolute `Path` blanked and no User Library
/// root**, leaving the project-relative route as the only way anything can resolve, and additionally
/// checks per reference that the rewrite reads back as `RelativePathType` 3 at the path the plan
/// said it wrote. The resolve asks the file system what is there; the per-reference check asks
/// whether the plan's two halves agree. Neither is deducible from the plan alone, which is why
/// nothing here pre-validates the plan's paths — a check on intentions would pass precisely when the
/// interesting bug is present.
///
/// ## What the gate must not reject
///
/// - **Pack samples with `includesCoreLibraryAndPackSamples` off** are left pointing at the pack on
///   purpose. Resolved inside staging they are `.missing`, so a blanket "zero missing" would abort
///   the archive the option exists to allow.
/// - **Empty sample slots** (`.unspecified`, §4.8's unfilled Drum Rack cells, four of them in the
///   real library) are never `.inProject`, so "every sample is in the project" would abort any
///   project with an unfilled DrumCell.
///
/// The gate is therefore stated over exactly the references the plan said it would put inside the
/// archive, and over nothing else.
public struct ArchiveCollector: Sendable {
    public typealias Copier = ObjectStore.Copier

    public var options: ArchiveCollectOptions
    /// Live's User Library root, for resolving `RelativePathType` 6. Injected, never defaulted from
    /// the environment in tests.
    public var userLibraryRoot: URL?
    public var packRoots: [URL]
    /// Resolution of the *source* project. On the developer's Mac every absolute `Path` in a real
    /// set exists, so a test that injects only the roots sees no library samples to collect at all.
    public var fileExistence: any FileExistenceChecking

    private let copyBytes: Copier

    public init(
        options: ArchiveCollectOptions = ArchiveCollectOptions(),
        userLibraryRoot: URL? = ProjectLayout.defaultUserLibraryRoot,
        packRoots: [URL] = ProjectLayout.defaultPackRoots,
        fileExistence: any FileExistenceChecking = FileManagerExistenceChecker(),
        copyBytes: @escaping Copier = ObjectStore.streamCopy
    ) {
        self.options = options
        self.userLibraryRoot = userLibraryRoot
        self.packRoots = packRoots
        self.fileExistence = fileExistence
        self.copyBytes = copyBytes
    }

    // MARK: - Where staging lives

    /// `~/Library/Application Support/Shelf/Archive Staging`.
    ///
    /// Shelf's own folder, never the project folder and never a destination (principle 2). A
    /// half-built archive copy is Shelf's working data, and `DestinationPolicy` already refuses a
    /// destination inside this tree, so putting it here keeps both promises at once.
    public static func defaultStagingRoot(fileManager: FileManager = .default) throws -> URL {
        let support = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false)
        return support
            .appendingPathComponent(AppInfo.storageDirectoryName, isDirectory: true)
            .appendingPathComponent("Archive Staging", isDirectory: true)
    }

    /// `<root>/<uuid>/<project name>`.
    ///
    /// The copy's own folder is named exactly like the project, because that name ends up inside the
    /// zip and then back on disk after an unarchive. The UUID above it is what lets the leaf be
    /// created with `withIntermediateDirectories: false`: two collect runs of the same project, or a
    /// run after a crash left a folder behind, cannot collide.
    public static func stagingFolder(
        forProjectNamed name: String,
        in root: URL,
        id: UUID = UUID()
    ) -> URL {
        root
            .appendingPathComponent(id.uuidString, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    // MARK: - Planning

    /// Everything in the project folder, as project-relative items, plus what the walk pruned.
    public struct Listing: Sendable, Equatable {
        public var items: [ArchiveCollectPlan.Item]
        /// Dot-folders and skipped names, recorded once each rather than per descendant: the walk
        /// does not descend into them, so their contents are never listed or sized.
        public var pruned: [ArchiveCollectPlan.Exclusion]
    }

    /// Walks the project folder. Reads directory entries and `lstat`s them; opens no file.
    ///
    /// Hand-written rather than `FileManager.enumerator(at:)` for the two reasons §4.1 records:
    /// `skipsPackageDescendants` silently hides real files inside ordinary folders carrying the
    /// Finder bundle bit, and a recursive walk can prune a folder before paying for its contents.
    public func listing(projectFolder: URL) throws -> Listing {
        var listing = Listing(items: [], pruned: [])
        try walk(folder: projectFolder, relative: "", into: &listing, fileManager: FileManager())
        listing.items.sort { $0.path < $1.path }
        listing.pruned.sort { $0.path < $1.path }
        return listing
    }

    /// Reads the project and decides what collect will do, without changing anything.
    ///
    /// `currentSetPath` is only consulted when `includesAllSetVersions` is off; `nil` means "the most
    /// recently modified set", which is §4.1's rule.
    public func plan(
        projectFolder: URL,
        stagingFolder: URL,
        currentSetPath: String? = nil
    ) throws -> ArchiveCollectPlan {
        let fileManager = FileManager()
        guard ProjectLayout.isDirectory(projectFolder, fileManager: fileManager) else {
            throw ArchiveCollectError.projectFolderMissing(path: PathKey.make(projectFolder))
        }

        let listing = try self.listing(projectFolder: projectFolder)
        let currentSet = currentSetPath
            ?? mostRecentlyModifiedSet(in: listing.items, projectFolder: projectFolder)

        var sets: [ArchiveCollectPlanner.SetInput] = []
        for item in listing.items where item.kind == .file {
            guard ProjectLayout.isSetFile(URL(fileURLWithPath: item.path)),
                  options.stagesSet(atProjectRelativePath: item.path, currentSetPath: currentSet)
            else { continue }
            try Task.checkCancellation()
            let document = try ALSParser.parse(
                fileURL: projectFolder.appendingPathComponent(item.path))
            sets.append(.init(path: item.path, references: document.sampleRefs))
        }

        return ArchiveCollectPlanner.plan(
            projectFolder: projectFolder,
            stagingFolder: stagingFolder,
            items: listing.items,
            pruned: listing.pruned,
            sets: sets,
            currentSetPath: currentSet,
            resolver: ALSSampleResolver(
                roots: ALSSampleRoots(
                    projectFolder: projectFolder,
                    userLibrary: userLibraryRoot,
                    packRoots: packRoots),
                fileExistence: fileExistence),
            options: options)
    }

    // MARK: - Doing it

    /// Refuses, with an explanation, any set that writes its sample paths in Live 10/11's nested
    /// `PathElement` form (GitHub #41).
    ///
    /// The splicer would refuse these too — it overwrites the bytes of an existing `Value`
    /// attribute and never writes an element in, because inventing one means re-serialising the
    /// `FileRef`, which is what "keep every other byte identical" rules out. But it would refuse
    /// them part-way through, after the project had been copied into staging, with an error naming
    /// a missing field. Checking first means the wizard can say what is actually true: this is an
    /// older set, and DESIGN.md §6.2's second collect option is the way to archive it.
    ///
    /// Only the sets that would actually be rewritten are read, which is the same set the splice
    /// loop below reads, so this costs one extra pass over those and nothing over the rest.
    private func refuseSetsSavedByAnOlderLive(_ plan: ArchiveCollectPlan) throws {
        for staged in plan.sets where !staged.edits.isEmpty {
            try Task.checkCancellation()
            let contents = try Data(
                contentsOf: plan.projectFolder.appendingPathComponent(staged.path))
            let xml = try ALSGunzip.decompressIfNeeded(contents)
            let map = try ALSFileRefLocator.locate(xml: xml)
            let legacy = map.legacyNestedPathSiteIndices
            guard legacy.isEmpty else {
                throw ArchiveCollectError.setSavedByAnOlderLive(
                    set: staged.path, referenceCount: legacy.count)
            }
        }
    }

    /// Builds the archive copy described by `plan`, then proves it resolves.
    ///
    /// Throws `CancellationError` when the surrounding `Task` is cancelled; this copies a whole
    /// project, so run it off the main actor.
    @discardableResult
    public func collect(_ plan: ArchiveCollectPlan) throws -> ArchiveCollectReport {
        let fileManager = FileManager()
        try check(plan, fileManager: fileManager)
        try refuseSetsSavedByAnOlderLive(plan)

        var report = ArchiveCollectReport(
            stagingFolder: plan.stagingFolder,
            directoriesCreated: 0,
            filesCopied: 0,
            symlinksCopied: 0,
            projectBytes: 0,
            samplesCollected: 0,
            collectedBytes: 0,
            sidecarsCollected: 0,
            setsRewritten: [],
            setsVerified: [],
            leftOutside: plan.sets.reduce(0) { $0 + $1.leftOutside.count },
            sizeMismatches: [])

        try makeStagingFolder(plan.stagingFolder, fileManager: fileManager)
        var created: Set<String> = [""]

        // Sets that are rewritten are written straight from the original rather than copied and then
        // edited in place: nothing in staging is ever overwritten, and the original is only read.
        let rewritten = Set(plan.sets.lazy.filter { !$0.edits.isEmpty }.map(\.path))

        for item in plan.items {
            try Task.checkCancellation()
            let components = try safeComponents(of: item.path)
            let target = components.reduce(plan.stagingFolder) {
                $0.appendingPathComponent($1, isDirectory: item.kind == .directory)
            }
            let source = plan.projectFolder.appendingPathComponent(item.path)

            switch item.kind {
            case .directory:
                try makeFolders(components, under: plan.stagingFolder, created: &created,
                                fileManager: fileManager)
                report.directoriesCreated += 1

            case .symlink:
                guard let linkTarget = item.linkTarget else { continue }
                try makeFolders(components.dropLast(), under: plan.stagingFolder, created: &created,
                                fileManager: fileManager)
                // Written back verbatim: following it would copy whatever it pointed at — possibly
                // the user's whole sample library — into the archive.
                try fileManager.createSymbolicLink(
                    atPath: target.path(percentEncoded: false), withDestinationPath: linkTarget)
                report.symlinksCopied += 1

            case .file:
                guard !rewritten.contains(item.path) else { continue }
                try makeFolders(components.dropLast(), under: plan.stagingFolder, created: &created,
                                fileManager: fileManager)
                report.projectBytes += try copy(source, to: target)
                report.filesCopied += 1
            }
        }

        for staged in plan.sets where !staged.edits.isEmpty {
            try Task.checkCancellation()
            let components = try safeComponents(of: staged.path)
            try makeFolders(components.dropLast(), under: plan.stagingFolder, created: &created,
                            fileManager: fileManager)
            let contents = try Data(
                contentsOf: plan.projectFolder.appendingPathComponent(staged.path))
            let spliced = try ALSFileRefSplicer.spliceSetFile(
                contents: contents, edits: staged.edits)
            try spliced.write(
                to: components.reduce(plan.stagingFolder) { $0.appendingPathComponent($1) },
                options: .withoutOverwriting)
            report.projectBytes += Int64(spliced.count)
            report.filesCopied += 1
            report.setsRewritten.append(staged.path)
        }

        for sample in plan.collected {
            try Task.checkCancellation()
            let components = try safeComponents(of: sample.relativePath)
            try makeFolders(components.dropLast(), under: plan.stagingFolder, created: &created,
                            fileManager: fileManager)
            report.collectedBytes += try copy(
                URL(fileURLWithPath: sample.sourcePath),
                to: components.reduce(plan.stagingFolder) { $0.appendingPathComponent($1) })
            report.samplesCollected += 1

            if let sidecar = sample.analysisSidecar(plan.options),
               fileManager.fileExists(atPath: sidecar.source) {
                report.collectedBytes += try copy(
                    URL(fileURLWithPath: sidecar.source),
                    to: plan.stagingFolder.appendingPathComponent(sidecar.relativePath))
                report.sidecarsCollected += 1
            }
        }

        try verify(plan, into: &report, fileManager: fileManager)
        return report
    }

    // MARK: - The gate

    /// Re-parses every staged set out of the archive copy and proves its samples resolve there by
    /// the project-relative route alone.
    private func verify(
        _ plan: ArchiveCollectPlan,
        into report: inout ArchiveCollectReport,
        fileManager: FileManager
    ) throws {
        // Deliberately the real file system, not `self.fileExistence`: the question is what landed
        // in staging a moment ago, and answering it from an injected stub would make the gate a
        // restatement of the plan.
        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: plan.stagingFolder, userLibrary: nil, packRoots: []),
            fileExistence: FileManagerExistenceChecker())

        for staged in plan.sets {
            try Task.checkCancellation()
            let document = try ALSParser.parse(
                fileURL: plan.stagingFolder.appendingPathComponent(staged.path))
            guard document.sampleRefs.count == staged.referenceCount else {
                throw ArchiveCollectError.referenceCountChanged(
                    set: staged.path,
                    planned: staged.referenceCount,
                    found: document.sampleRefs.count)
            }

            let edits = Dictionary(uniqueKeysWithValues: staged.edits.map { ($0.index, $0) })
            let leftOutside = Set(staged.leftOutside.map(\.index))

            for (index, reference) in document.sampleRefs.enumerated() {
                // §4.8: a `FileRef` naming no file at all is an empty slot, not a missing sample.
                // Judged on the reference as written, before the blanking below, so a reference that
                // somehow carries only a `Path` is not mistaken for an empty one and waved through.
                guard ALSSampleResolver.hasAnyPathInformation(reference) else { continue }
                guard !leftOutside.contains(index) else { continue }

                if let edit = edits[index] {
                    guard reference.relativePathType == 3 else {
                        throw ArchiveCollectError.notProjectRelative(
                            set: staged.path, index: index,
                            relativePathType: reference.relativePathType)
                    }
                    guard let expected = edit.relativePath,
                          PathKey.normalise(reference.relativePath ?? "") == PathKey.normalise(expected)
                    else {
                        throw ArchiveCollectError.relativePathNotAsPlanned(
                            set: staged.path, index: index,
                            expected: edit.relativePath ?? "", actual: reference.relativePath)
                    }
                }

                // The trap, closed: with `Path` blanked and no User Library root, the only candidate
                // left for a type 3 reference is the project folder — which here is staging.
                var relativeOnly = reference
                relativeOnly.path = nil
                let resolved = resolver.resolve([relativeOnly]).samples.first
                guard let resolved, resolved.location == .inProject else {
                    throw ArchiveCollectError.relativeRouteFailed(
                        set: staged.path,
                        index: index,
                        relativePath: reference.relativePath,
                        fileName: reference.fileName)
                }

                if let recorded = reference.originalFileSize, let resolvedPath = resolved.resolvedPath,
                   let found = (try? fileManager.attributesOfItem(atPath: resolvedPath)[.size]
                    as? NSNumber)??.int64Value,
                   found != recorded {
                    report.sizeMismatches.append(.init(
                        set: staged.path,
                        index: index,
                        relativePath: reference.relativePath ?? "",
                        recorded: recorded,
                        found: found))
                }
            }

            report.setsVerified.append(staged.path)
        }
    }

    // MARK: - Checks before anything is created

    /// Everything that can be decided before a folder exists, so a refusal leaves no half-built copy.
    private func check(_ plan: ArchiveCollectPlan, fileManager: FileManager) throws {
        guard ProjectLayout.isDirectory(plan.projectFolder, fileManager: fileManager) else {
            throw ArchiveCollectError.projectFolderMissing(path: PathKey.make(plan.projectFolder))
        }
        let projectKey = PathKey.make(plan.projectFolder)
        let stagingKey = PathKey.make(plan.stagingFolder)
        if PathKey.relativeComponents(of: stagingKey, under: projectKey) != nil {
            throw ArchiveCollectError.stagingInsideProject(staging: stagingKey, project: projectKey)
        }
        if PathKey.relativeComponents(of: projectKey, under: stagingKey) != nil {
            throw ArchiveCollectError.projectInsideStaging(project: projectKey, staging: stagingKey)
        }
        guard plan.isArchivable else {
            throw ArchiveCollectError.samplesMissing(plan.missingSampleDescriptions)
        }

        let copied = Set(plan.items.lazy.filter { $0.kind == .file }.map(\.path))
        for staged in plan.sets {
            guard copied.contains(staged.path) else {
                throw ArchiveCollectError.setNotCopied(path: staged.path)
            }
            let leftOutside = Set(staged.leftOutside.map(\.index))
            var seen: Set<Int> = []
            for edit in staged.edits {
                guard seen.insert(edit.index).inserted else {
                    throw ArchiveCollectError.contradictoryPlan(
                        set: staged.path, index: edit.index, detail: "two edits for one reference")
                }
                guard !leftOutside.contains(edit.index) else {
                    throw ArchiveCollectError.contradictoryPlan(
                        set: staged.path, index: edit.index,
                        detail: "rewritten and left outside at once")
                }
            }
        }
    }

    // MARK: - Writing

    private func makeStagingFolder(_ folder: URL, fileManager: FileManager) throws {
        do {
            try fileManager.createDirectory(
                at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            // The leaf without intermediates: "already there" then arrives as a failure rather than
            // as silent reuse of somebody else's folder (principle 3).
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch {
            throw ArchiveCollectError.stagingFolderNotCreated(
                path: PathKey.make(folder), underlying: String(describing: error))
        }
    }

    /// Creates any folder in `components` this run has not created yet.
    ///
    /// Throwing when something is already in the way is the point: only folders this run made are
    /// written into, so a symlink listed before a file beneath it cannot become a write that leaves
    /// the staging folder. Same rule as `RestoreRunner`.
    private func makeFolders(
        _ components: some Sequence<String>,
        under root: URL,
        created: inout Set<String>,
        fileManager: FileManager
    ) throws {
        var url = root
        var key = ""
        for component in components {
            url = url.appendingPathComponent(component, isDirectory: true)
            key = key.isEmpty ? component : "\(key)/\(component)"
            if created.contains(key) { continue }
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
            created.insert(key)
        }
    }

    /// Copies one file and checks the bytes that landed (principle 4). Returns the size copied.
    private func copy(_ source: URL, to target: URL) throws -> Int64 {
        let expected: String
        do {
            expected = try FileHash.sha256Hex(contentsOf: source)
        } catch {
            throw ArchiveCollectError.sourceUnreadable(path: PathKey.make(source))
        }
        let written = try copyBytes(source, target)
        let actual = try FileHash.sha256Hex(contentsOf: target)
        guard actual == expected else {
            throw ArchiveCollectError.copyVerificationFailed(
                path: PathKey.make(target), expected: expected, actual: actual)
        }
        return written
    }

    /// Project-relative paths come off a disk and out of `.als` text, so they go through the same
    /// rules a restore applies to a manifest path before they become a `URL` (`RestoreRelativePath`).
    private func safeComponents(of path: String) throws -> [String] {
        switch RestoreRelativePath.verdict(for: path) {
        case .safe(let components): return components
        case .unsafe: throw ArchiveCollectError.unsafeRelativePath(path)
        }
    }

    // MARK: - Walking the project

    private func walk(
        folder: URL,
        relative: String,
        into listing: inout Listing,
        fileManager: FileManager
    ) throws {
        let folderPath = folder.path(percentEncoded: false)
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: folderPath)
        } catch {
            // Loud, for the reason `SnapshotFileLister` is: an archive that silently omits a folder
            // it could not open looks complete and opens with half the project missing.
            throw ArchiveCollectError.sourceUnreadable(path: PathKey.normalise(folderPath))
        }

        for name in names {
            try Task.checkCancellation()
            let child = folder.appendingPathComponent(name)
            let childPath = child.path(percentEncoded: false)
            // Live stores names as text while the volume hands them back in whatever normalisation
            // it prefers, so every path that is compared or written is precomposed first.
            let path = relative.isEmpty
                ? PathKey.normalise(name)
                : "\(relative)/\(PathKey.normalise(name))"

            let attributes: [FileAttributeKey: Any]
            do {
                // lstat, not stat: a symlink reports itself here rather than its target.
                attributes = try fileManager.attributesOfItem(atPath: childPath)
            } catch {
                throw ArchiveCollectError.sourceUnreadable(path: PathKey.normalise(childPath))
            }
            let size = (attributes[.size] as? NSNumber)?.int64Value
            let kind: ArchiveCollectPlan.Item.Kind
            switch attributes[.type] as? FileAttributeType {
            case .typeSymbolicLink: kind = .symlink
            case .typeDirectory: kind = .directory
            case .typeRegular: kind = .file
            default:
                // A fifo, socket or device node: not something a Live project contains, and reading
                // one could block for ever.
                continue
            }

            if let reason = prunedReason(name: name) {
                listing.pruned.append(ArchiveCollectPlan.Exclusion(
                    path: path, kind: kind, size: size, reason: reason))
                continue
            }

            switch kind {
            case .symlink:
                listing.items.append(.init(
                    path: path,
                    kind: .symlink,
                    size: size,
                    linkTarget: try fileManager.destinationOfSymbolicLink(atPath: childPath)))
            case .directory:
                listing.items.append(.init(path: path, kind: .directory))
                try walk(folder: child, relative: path, into: &listing, fileManager: fileManager)
            case .file:
                listing.items.append(.init(path: path, kind: .file, size: size))
            }
        }
    }

    /// Only the rules that let the walk stop early. Everything else the options decide is applied by
    /// the planner, which can see what the sets reference and so can keep a file an option would
    /// otherwise drop.
    private func prunedReason(name: String) -> ArchiveCollectPlan.Exclusion.Reason? {
        if options.skippedFileNames.contains(name) { return .skippedName }
        if options.skipsDotEntries, name.hasPrefix(".") { return .dotEntry }
        return nil
    }

    /// DESIGN.md §4.1's current set: the most recently modified `.als` outside `Backup/`.
    private func mostRecentlyModifiedSet(
        in items: [ArchiveCollectPlan.Item],
        projectFolder: URL
    ) -> String? {
        let fileManager = FileManager()
        var best: (path: String, modified: Date)?
        for item in items where item.kind == .file {
            guard ProjectLayout.isSetFile(URL(fileURLWithPath: item.path)),
                  item.path.split(separator: "/").first.map(String.init)
                      != ProjectLayout.backupFolderName
            else { continue }
            let url = projectFolder.appendingPathComponent(item.path)
            let attributes = try? fileManager.attributesOfItem(
                atPath: url.path(percentEncoded: false))
            guard let modified = attributes?[.modificationDate] as? Date else { continue }
            if best == nil || modified > best!.modified { best = (item.path, modified) }
        }
        return best?.path
    }
}
