import Foundation

/// DESIGN.md §6's five steps, run in order.
///
/// Each step is already built and tested on its own — `ArchiveCollector`, `ArchiveBuilder`,
/// `ArchiveCopier`, `ArchiveAfterwards`. What this adds is the sequencing, and the rule that each
/// step only starts when the one before it succeeded: §6.5 moves a project folder to the Bin, and
/// the only thing standing between a user and a lost project is that the steps before it really
/// did verify.
public struct ArchiveRunner: Sendable {
    public enum Step: String, Sendable, Equatable, CaseIterable {
        case check
        case collect
        case zip
        case copy
        case afterwards

        public var title: String {
            switch self {
            case .check: "Check"
            case .collect: "Collect all samples"
            case .zip: "Zip it up"
            case .copy: "Copy and verify"
            case .afterwards: "Afterwards"
            }
        }
    }

    public struct Progress: Sendable, Equatable {
        public var step: Step
        public var detail: String

        public init(step: Step, detail: String) {
            self.step = step
            self.detail = detail
        }
    }

    /// What a finished run produced. The Bin move is deliberately **not** done here: it is the
    /// user's choice taken after they have seen the copies verify, so the runner reports the
    /// verdict and the caller acts on it.
    public struct Result: Sendable, Equatable {
        public var archive: ArchiveRecord
        public var zipFile: URL
        public var copies: [ArchiveCopyOutcome]
        public var binVerdict: ArchiveAfterwards.BinVerdict
        public var collectReport: ArchiveCollectReport

        public var everyCopyVerified: Bool { copies.allSatisfy(\.isVerified) }
    }

    let database: ShelfDatabase
    public var collector: ArchiveCollector
    public var builder: ArchiveBuilder
    public var copier: ArchiveCopier

    public init(
        database: ShelfDatabase,
        collector: ArchiveCollector,
        zip: any ZipArchiving,
        copierOptions: ArchiveCopier.Options = ArchiveCopier.Options()
    ) {
        self.database = database
        self.collector = collector
        self.builder = ArchiveBuilder(zip: zip)
        self.copier = ArchiveCopier(database: database, zip: zip, options: copierOptions)
    }

    /// Step 1 on its own, so the wizard can show the check before the user commits to anything.
    ///
    /// Reads from the database rather than the disk: the indexer has already resolved every
    /// sample and matched every plugin, and asking again would only disagree with what the
    /// Library is showing.
    public func check(projectID: Int64) async throws -> ArchiveCheck {
        let library = database.library
        guard let project = try await library.project(id: projectID) else {
            throw ArchiveRunnerError.unknownProject(id: projectID)
        }
        let sets = try await library.sets(projectID: projectID)
        let missing = try await library.missingSamples(projectID: projectID)
        var sampleCount = 0
        for set in sets {
            guard let setID = set.id else { continue }
            sampleCount += try await library.sampleCounts(setID: setID).values.reduce(0, +)
        }
        return ArchiveCheck(
            projectName: project.displayName,
            setCount: sets.count,
            foundCount: sampleCount - missing.count,
            missingSampleCount: missing.count,
            missingSampleNames: missing.compactMap { $0.path }
                .map { URL(fileURLWithPath: $0).lastPathComponent },
            liveVersion: sets.compactMap(\.liveVersion).last)
    }

    /// Steps 2–4. Returns once every destination has been copied to and read back.
    ///
    /// Hashes, zips and extracts whole projects, so run it off the main actor.
    public func run(
        projectID: Int64,
        projectFolder: URL,
        destinations: [DestinationRecord],
        stagingRoot: URL,
        manifest: @Sendable (ArchiveCollectReport) -> ArchiveManifest,
        originalChoice: ArchiveAfterwards.OriginalChoice = .keep,
        now: Date = Date(),
        progress: @Sendable (Progress) -> Void = { _ in }
    ) async throws -> Result {
        let check = try await check(projectID: projectID)
        guard check.canArchive else {
            throw ArchiveRunnerError.blockedByMissingSamples(count: check.missingSampleCount)
        }
        progress(Progress(step: .check, detail: "\(check.sampleCount) samples, nothing missing"))

        // Step 2.
        let staging = ArchiveCollector.stagingFolder(
            forProjectNamed: projectFolder.lastPathComponent, in: stagingRoot)
        let plan = try collector.plan(projectFolder: projectFolder, stagingFolder: staging)
        let collected = try collector.collect(plan)
        progress(Progress(
            step: .collect,
            detail: "\(collected.samplesCollected) samples collected, "
                + "\(collected.setsVerified.count) sets repointed and checked"))
        try Task.checkCancellation()

        // Step 3.
        let built = try builder.build(
            stagingFolder: collected.stagingFolder, manifest: manifest(collected))
        progress(Progress(step: .zip, detail: built.zipName))
        try Task.checkCancellation()

        let archive = try await database.archives.record(
            ArchiveRecord(
                projectID: projectID,
                zipName: built.zipName,
                size: built.size,
                sha256: built.sha256,
                createdAt: now,
                archiveTxt: built.archiveText,
                liveVersion: check.liveVersion,
                originalFolderPath: PathKey.make(projectFolder)))

        // Step 4. One destination at a time: a half-copied archive on two drives at once is
        // harder to reason about than a slow one.
        var copies: [ArchiveCopyOutcome] = []
        for destination in destinations {
            try Task.checkCancellation()
            let outcome = try await copier.copy(
                archive: archive, zipFile: built.zipFile, to: destination, now: now)
            copies.append(outcome)
            progress(Progress(
                step: .copy,
                detail: "\(destination.name): \(outcome.state.displayName)"))
        }

        // Step 5 is reported, not performed.
        let statuses = copies.map { outcome in
            ArchiveAfterwards.CopyStatus(
                destinationID: outcome.destinationID,
                destinationName: destinations
                    .first { $0.id == outcome.destinationID }?.name ?? "destination",
                kind: destinations
                    .first { $0.id == outcome.destinationID }?.kind ?? .external,
                state: ArchiveAfterwards.CopyState(rawValue: outcome.state.rawValue) ?? .failed,
                message: outcome.message)
        }
        let verdict = ArchiveAfterwards.binVerdict(choice: originalChoice, copies: statuses)
        progress(Progress(step: .afterwards, detail: verdict.movesOriginalToBin
            ? "Every copy verified"
            : "The original stays where it is"))

        return Result(
            archive: archive,
            zipFile: built.zipFile,
            copies: copies,
            binVerdict: verdict,
            collectReport: collected)
    }
}

/// Step 1's answer (DESIGN.md §6.1).
public struct ArchiveCheck: Sendable, Equatable {
    public var projectName: String
    public var setCount: Int
    /// Samples that resolved to a real file.
    public var foundCount: Int
    public var missingSampleCount: Int
    /// A few names, so the wizard can say which rather than only how many.
    public var missingSampleNames: [String]
    public var liveVersion: String?

    /// §6.1: "Block if any sample is missing." A missing plugin only warns, and is not here.
    public var canArchive: Bool { missingSampleCount == 0 }

    /// Every sample the project references, missing ones included.
    public var sampleCount: Int { foundCount + missingSampleCount }

    /// The mockup reads "518 found, 0 missing", so "found" means *resolved* — counting the
    /// missing ones among the found would make the two numbers overlap and the line nonsense.
    public var summary: String {
        "\(foundCount) found, \(missingSampleCount) missing"
    }

    public init(
        projectName: String,
        setCount: Int,
        foundCount: Int,
        missingSampleCount: Int,
        missingSampleNames: [String] = [],
        liveVersion: String? = nil
    ) {
        self.projectName = projectName
        self.setCount = setCount
        self.foundCount = foundCount
        self.missingSampleCount = missingSampleCount
        self.missingSampleNames = missingSampleNames
        self.liveVersion = liveVersion
    }
}

public enum ArchiveRunnerError: Error, Equatable, Sendable, CustomStringConvertible {
    case unknownProject(id: Int64)
    case blockedByMissingSamples(count: Int)

    public var description: String {
        switch self {
        case .unknownProject(let id):
            "There is no project with id \(id)"
        case .blockedByMissingSamples(let count):
            "\(count) sample\(count == 1 ? " is" : "s are") missing. Find "
                + "\(count == 1 ? "it" : "them") in Live first — an archive is only worth having "
                + "if it opens with everything in it."
        }
    }
}
