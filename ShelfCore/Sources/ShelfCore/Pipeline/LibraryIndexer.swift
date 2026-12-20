import Foundation

/// Scan → parse → resolve → save, as one cancellable operation (DESIGN.md 4.1).
///
/// An actor so two refreshes cannot interleave over the same database, and so the FSEvents-driven
/// `refreshProject(at:)` queues behind a full run instead of racing it.
///
/// The parse cache is the point as much as the wiring: the real library is 593 sets and roughly
/// 5 GB of XML, so a set whose path, size and modification time are unchanged is never read again
/// and its existing sample and plugin rows are left alone.
public actor LibraryIndexer {

    // MARK: - Options

    public struct Options: Sendable {
        /// Defaults to `~/Music/Ableton/User Library`; nil means the set has no User Library to
        /// resolve `RelativePathType` 6 against, so those samples read as missing.
        public var userLibraryRoot: URL?
        /// Only used to classify a resolved sample as Core Library / Pack (DESIGN.md 4.8).
        public var packRoots: [URL]
        /// Pack content is not a project (DESIGN.md 4.1, decided 2026-12-20).
        public var excludesPackLibraries: Bool
        /// Parse the sets in `Backup/` too. On by default: "Set versions" (DESIGN.md 4.5) is built
        /// from them, and they are the only record of a save Live has since deleted.
        public var parsesBackups: Bool
        /// Bounded so peak memory stays sane: one in-flight set costs its gzip bytes plus several
        /// MB of decompressed XML.
        public var maxConcurrentParses: Int
        /// How many projects are parsed before their rows are written. Small, so a cold run
        /// publishes results into the UI as it goes rather than at the end.
        public var projectsPerSaveBatch: Int

        public init() {
            userLibraryRoot = ProjectLayout.defaultUserLibraryRoot
            packRoots = ProjectLayout.defaultPackRoots
            excludesPackLibraries = true
            parsesBackups = true
            maxConcurrentParses = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))
            projectsPerSaveBatch = 8
        }
    }

    // MARK: - Progress

    public struct Progress: Sendable, Equatable {
        public enum Phase: String, Sendable, Equatable, CaseIterable {
            case scanning
            case parsing
            case saving
            case finished
        }

        public var phase: Phase
        public var projectsFound: Int
        public var setsParsed: Int
        public var setsTotal: Int
        /// The set or project currently being worked on, for the status line.
        public var currentName: String?
        /// nil while scanning: the total is not known until the walk finishes.
        public var fractionComplete: Double?

        public init(
            phase: Phase,
            projectsFound: Int = 0,
            setsParsed: Int = 0,
            setsTotal: Int = 0,
            currentName: String? = nil,
            fractionComplete: Double? = nil
        ) {
            self.phase = phase
            self.projectsFound = projectsFound
            self.setsParsed = setsParsed
            self.setsTotal = setsTotal
            self.currentName = currentName
            self.fractionComplete = fractionComplete
        }
    }

    public typealias Phase = Progress.Phase

    // MARK: - Summary

    public struct Summary: Sendable, Equatable {
        /// One set that could not be read. A run never stops for these: of 593 real sets some are
        /// truncated, some live on a volume that is no longer mounted.
        public struct Failure: Sendable, Equatable {
            public var path: String
            public var reason: String

            public init(path: String, reason: String) {
                self.path = path
                self.reason = reason
            }
        }

        public var projectsIndexed: Int
        /// Sets read from disk in this run.
        public var setsParsed: Int
        /// Sets skipped because path, size and modification time were unchanged.
        public var setsFromCache: Int
        /// Counted over each project's *current* set, which is what the library table warns about.
        public var projectsWithMissingSamples: Int
        public var missingSampleCount: Int
        public var duration: TimeInterval
        public var failures: [Failure]

        public init(
            projectsIndexed: Int = 0,
            setsParsed: Int = 0,
            setsFromCache: Int = 0,
            projectsWithMissingSamples: Int = 0,
            missingSampleCount: Int = 0,
            duration: TimeInterval = 0,
            failures: [Failure] = []
        ) {
            self.projectsIndexed = projectsIndexed
            self.setsParsed = setsParsed
            self.setsFromCache = setsFromCache
            self.projectsWithMissingSamples = projectsWithMissingSamples
            self.missingSampleCount = missingSampleCount
            self.duration = duration
            self.failures = failures
        }
    }

    public typealias Failure = Summary.Failure

    // MARK: - Creation

    public let options: Options
    private let database: ShelfDatabase
    private let fileExistence: any FileExistenceChecking

    public init(
        database: ShelfDatabase,
        options: Options = Options(),
        fileExistence: any FileExistenceChecking = FileManagerExistenceChecker()
    ) {
        self.database = database
        self.options = options
        self.fileExistence = fileExistence
    }

    // MARK: - Refreshing

    /// Indexes everything under `roots`.
    ///
    /// Projects that have disappeared are deliberately left in the database: pruning them destroys
    /// the user's status, rating, notes and to-dos, and an unmounted drive looks exactly like a
    /// deleted project. `LibraryStore.pruneProjects` exists for when the user asks.
    @discardableResult
    public func refresh(
        roots: [URL],
        progress: @Sendable @escaping (Progress) -> Void = { _ in }
    ) async throws -> Summary {
        let startedAt = Date()
        progress(Progress(phase: .scanning))

        let projects = try scan(roots: roots, progress: progress)
        return try await index(projects, startedAt: startedAt, progress: progress)
    }

    /// Re-indexes one project folder, for FSEvents and for "rescan this project".
    ///
    /// A nested project inside `folder` is indexed as its own project, exactly as a full run would
    /// treat it.
    public func refreshProject(at folder: URL) async throws {
        _ = try await refreshProject(at: folder, progress: { _ in })
    }

    @discardableResult
    public func refreshProject(
        at folder: URL,
        progress: @Sendable @escaping (Progress) -> Void
    ) async throws -> Summary {
        let projects = try scan(roots: [folder], progress: progress)
        return try await index(projects, startedAt: Date(), progress: progress)
    }

    // MARK: - Scanning

    private func scan(
        roots: [URL],
        progress: @Sendable @escaping (Progress) -> Void
    ) throws -> [DiscoveredProject] {
        var scannerOptions = ProjectScanner.Options()
        scannerOptions.excludesPackLibraries = options.excludesPackLibraries
        return try ProjectScanner(options: scannerOptions).scan(roots: roots) { scan in
            progress(Progress(
                phase: .scanning,
                projectsFound: scan.projectsFound,
                setsTotal: scan.setFilesFound,
                currentName: scan.currentPath.map { ($0 as NSString).lastPathComponent }))
        }
    }

    // MARK: - Indexing

    private func index(
        _ projects: [DiscoveredProject],
        startedAt: Date,
        progress: @Sendable @escaping (Progress) -> Void
    ) async throws -> Summary {
        try Task.checkCancellation()

        let setsTotal = projects.reduce(0) { $0 + setFiles(of: $1).count }
        var summary = Summary()
        var folderPaths: [String] = []

        var start = projects.startIndex
        while start < projects.endIndex {
            try Task.checkCancellation()
            let end = min(start + max(1, options.projectsPerSaveBatch), projects.endIndex)
            let batch = Array(projects[start..<end])
            start = end

            var inputs: [ProjectScanInput] = []
            inputs.reserveCapacity(batch.count)
            for project in batch {
                inputs.append(try await scanInput(
                    for: project,
                    summary: &summary,
                    setsTotal: setsTotal,
                    projectsFound: projects.count,
                    progress: progress))
                folderPaths.append(PathKey.make(project.folder))
            }

            progress(Progress(
                phase: .saving,
                projectsFound: projects.count,
                setsParsed: summary.setsParsed + summary.setsFromCache,
                setsTotal: setsTotal,
                currentName: batch.last?.name,
                fractionComplete: fraction(summary.setsParsed + summary.setsFromCache, of: setsTotal)))
            try await database.library.save(inputs)
        }

        summary.projectsIndexed = projects.count
        let missing = try await missingSampleTotals(folderPaths: folderPaths)
        summary.projectsWithMissingSamples = missing.projects
        summary.missingSampleCount = missing.samples
        summary.duration = Date().timeIntervalSince(startedAt)

        progress(Progress(
            phase: .finished,
            projectsFound: projects.count,
            setsParsed: summary.setsParsed + summary.setsFromCache,
            setsTotal: setsTotal,
            fractionComplete: 1))
        return summary
    }

    private func setFiles(of project: DiscoveredProject) -> [(file: DiscoveredFile, isBackup: Bool)] {
        project.sets.map { ($0.file, false) }
            + (options.parsesBackups ? project.backups.map { ($0.file, true) } : [])
    }

    private func scanInput(
        for project: DiscoveredProject,
        summary: inout Summary,
        setsTotal: Int,
        projectsFound: Int,
        progress: @Sendable @escaping (Progress) -> Void
    ) async throws -> ProjectScanInput {
        let folderPath = PathKey.make(project.folder)
        let existing = try await existingRows(folderPath: folderPath)
        let files = setFiles(of: project)

        var inputsByPath: [String: SetScanInput] = [:]
        var jobs: [SetJob] = []
        for (file, isBackup) in files {
            let path = PathKey.make(file.url)
            if let cached = existing.sets[path], isUnchanged(file, cached) {
                var record = cached
                record.isBackup = isBackup
                inputsByPath[path] = SetScanInput(setFile: record, contentParsed: false)
                summary.setsFromCache += 1
            } else {
                jobs.append(SetJob(
                    projectFolder: project.folder,
                    file: file,
                    isBackup: isBackup))
            }
        }

        if !jobs.isEmpty {
            let outcomes = try await parse(
                jobs,
                summary: &summary,
                setsTotal: setsTotal,
                projectsFound: projectsFound,
                progress: progress)
            for outcome in outcomes {
                inputsByPath[outcome.input.setFile.path] = outcome.input
            }
        }

        return ProjectScanInput(
            folderPath: folderPath,
            displayName: project.name,
            createdAt: creationDate(of: project.folder),
            lastModified: project.lastModified,
            sets: files.compactMap { inputsByPath[PathKey.make($0.file.url)] },
            currentSetPath: project.currentSet.map { PathKey.make($0.url) },
            bounces: bounces(for: project, existing: existing.bounces))
    }

    // MARK: - The parse cache

    /// A set is skipped when its path, size and modification time are unchanged *and* the stored
    /// row was actually parsed once. `trackCount` is the marker: a row written for a set that
    /// failed to parse has none, so the next run tries it again.
    private func isUnchanged(_ file: DiscoveredFile, _ record: SetFileRecord) -> Bool {
        record.trackCount != nil
            && record.size == file.size
            && abs(record.mtime - file.modified.timeIntervalSince1970) < 0.000_001
    }

    private func existingRows(
        folderPath: String
    ) async throws -> (sets: [String: SetFileRecord], bounces: [String: BounceRecord]) {
        guard let project = try await database.library.project(folderPath: folderPath),
              let projectID = project.id
        else { return ([:], [:]) }

        // `setFingerprints` is the cheap "has anything changed" read; the full rows are only
        // fetched to be written back unchanged, which is what keeps a cached set's tempo, version
        // and parsed_json from being overwritten with nulls.
        let fingerprints = try await database.library.setFingerprints(projectID: projectID)
        var sets: [String: SetFileRecord] = [:]
        if !fingerprints.isEmpty {
            for record in try await database.library.sets(projectID: projectID) {
                sets[record.path] = record
            }
        }

        var bounces: [String: BounceRecord] = [:]
        for record in try await database.library.bounces(projectID: projectID) {
            bounces[record.path] = record
        }
        return (sets, bounces)
    }

    // MARK: - Parsing

    private struct SetJob: Sendable {
        let projectFolder: URL
        let file: DiscoveredFile
        let isBackup: Bool
    }

    private struct SetOutcome: Sendable {
        let input: SetScanInput
        let name: String
        let failure: Failure?
    }

    private func parse(
        _ jobs: [SetJob],
        summary: inout Summary,
        setsTotal: Int,
        projectsFound: Int,
        progress: @Sendable @escaping (Progress) -> Void
    ) async throws -> [SetOutcome] {
        let limit = max(1, options.maxConcurrentParses)
        let userLibraryRoot = options.userLibraryRoot
        let packRoots = options.packRoots
        let fileExistence = self.fileExistence

        var outcomes: [SetOutcome] = []
        outcomes.reserveCapacity(jobs.count)
        var parsed = summary.setsParsed
        let fromCache = summary.setsFromCache
        var failures = summary.failures

        try await withThrowingTaskGroup(of: SetOutcome.self) { group in
            var next = jobs.startIndex
            func addNext() {
                guard next < jobs.endIndex else { return }
                let job = jobs[next]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    return Self.parse(
                        job,
                        userLibraryRoot: userLibraryRoot,
                        packRoots: packRoots,
                        fileExistence: fileExistence)
                }
            }

            for _ in 0..<limit { addNext() }

            while let outcome = try await group.next() {
                outcomes.append(outcome)
                parsed += 1
                if let failure = outcome.failure { failures.append(failure) }
                progress(Progress(
                    phase: .parsing,
                    projectsFound: projectsFound,
                    setsParsed: parsed + fromCache,
                    setsTotal: setsTotal,
                    currentName: outcome.name,
                    fractionComplete: fraction(parsed + fromCache, of: setsTotal)))
                addNext()
            }
        }

        summary.setsParsed = parsed
        summary.failures = failures
        return outcomes
    }

    /// Runs off the actor, one set per task. A corrupt, truncated or unreadable set becomes a
    /// `Failure` and an unparsed row; it never stops the run.
    nonisolated private static func parse(
        _ job: SetJob,
        userLibraryRoot: URL?,
        packRoots: [URL],
        fileExistence: any FileExistenceChecking
    ) -> SetOutcome {
        let name = job.file.url.lastPathComponent
        do {
            let document = try ALSParser.parse(fileURL: job.file.url)
            let resolver = ALSSampleResolver(
                roots: ALSSampleRoots(
                    projectFolder: job.projectFolder,
                    userLibrary: userLibraryRoot,
                    packRoots: packRoots),
                fileExistence: fileExistence)
            let resolution = resolver.resolve(document)
            return SetOutcome(
                input: SetRecordBuilder.setScanInput(
                    document: document,
                    resolution: resolution,
                    file: job.file,
                    isBackup: job.isBackup),
                name: name,
                failure: nil)
        } catch {
            return SetOutcome(
                // `contentParsed: false`, so a set that has become unreadable keeps the samples and
                // plugins an earlier run found instead of appearing to have none.
                input: SetScanInput(
                    setFile: SetRecordBuilder.unparsedRecord(file: job.file, isBackup: job.isBackup),
                    contentParsed: false),
                name: name,
                failure: Failure(
                    path: job.file.url.path(percentEncoded: false),
                    reason: reason(for: error)))
        }
    }

    nonisolated static func reason(for error: any Error) -> String {
        if let error = error as? ALSParseError { return error.description }
        return (error as NSError).localizedDescription
    }

    // MARK: - Bounces

    /// DESIGN.md 4.9. A bounce whose size and modification time are unchanged is written back
    /// exactly as stored, because `LibraryStore.save` would otherwise drop the loudness analysis
    /// and the waveform peaks the audio phase cached against it.
    private func bounces(for project: DiscoveredProject, existing: [String: BounceRecord]) -> [BounceRecord] {
        let found = (try? BounceScanner.bounces(inProjectFolder: project.folder)) ?? []
        return found.map { bounce in
            let path = PathKey.make(bounce.url)
            let mtime = bounce.modified.timeIntervalSince1970
            if let stored = existing[path],
               stored.size == bounce.size,
               abs(stored.mtime - mtime) < 0.000_001 {
                return stored
            }
            return BounceRecord(path: path, size: bounce.size, mtime: mtime)
        }
    }

    // MARK: - Reporting

    private func missingSampleTotals(folderPaths: [String]) async throws -> (projects: Int, samples: Int) {
        guard !folderPaths.isEmpty else { return (0, 0) }
        let wanted = Set(folderPaths)
        let summaries = try await database.library.projectSummaries()
            .filter { wanted.contains($0.project.folderPath) }
            .filter { $0.missingSampleCount > 0 }
        return (summaries.count, summaries.reduce(0) { $0 + $1.missingSampleCount })
    }

    private func creationDate(of folder: URL) -> Date? {
        try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    private func fraction(_ done: Int, of total: Int) -> Double? {
        guard total > 0 else { return nil }
        return min(1, Double(done) / Double(total))
    }
}
