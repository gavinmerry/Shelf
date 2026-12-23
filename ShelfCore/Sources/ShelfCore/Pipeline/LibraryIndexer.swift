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
        /// Supplied by the app target (DESIGN.md 4.9, 7). nil means bounces are catalogued but not
        /// measured, which is what every test that does not care about audio wants.
        public var bounceAnalyser: (any BounceAnalysing)?
        /// DESIGN.md 4.9: "e.g. 2,000 min/max points".
        public var peakBuckets: Int
        /// Bounded for the same reason as `maxConcurrentParses`: one in-flight bounce costs a
        /// decode buffer and its envelope.
        public var maxConcurrentAnalyses: Int

        public init() {
            userLibraryRoot = ProjectLayout.defaultUserLibraryRoot
            packRoots = ProjectLayout.defaultPackRoots
            excludesPackLibraries = true
            parsesBackups = true
            maxConcurrentParses = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))
            projectsPerSaveBatch = 8
            bounceAnalyser = nil
            peakBuckets = 2_000
            maxConcurrentAnalyses = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        }
    }

    // MARK: - Progress

    public struct Progress: Sendable, Equatable {
        public enum Phase: String, Sendable, Equatable, CaseIterable {
            case scanning
            case parsing
            case saving
            /// Measuring bounces that have no stored analysis yet. The user accepts a wait on a
            /// first import, but only a visible one, so this phase reports a real count.
            case analysingBounces
            case finished
        }

        public var phase: Phase
        public var projectsFound: Int
        public var setsParsed: Int
        public var setsTotal: Int
        /// Bounces dealt with so far out of the ones that needed measuring, failures included:
        /// this drives a percentage, and a file that cannot be decoded is still done with.
        public var bouncesAnalysed: Int
        public var bouncesTotal: Int
        /// The set or project currently being worked on, for the status line.
        public var currentName: String?
        /// nil while scanning: the total is not known until the walk finishes.
        public var fractionComplete: Double?

        public init(
            phase: Phase,
            projectsFound: Int = 0,
            setsParsed: Int = 0,
            setsTotal: Int = 0,
            bouncesAnalysed: Int = 0,
            bouncesTotal: Int = 0,
            currentName: String? = nil,
            fractionComplete: Double? = nil
        ) {
            self.phase = phase
            self.projectsFound = projectsFound
            self.setsParsed = setsParsed
            self.setsTotal = setsTotal
            self.bouncesAnalysed = bouncesAnalysed
            self.bouncesTotal = bouncesTotal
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
        /// Bounces measured and stored in this run.
        public var bouncesAnalysed: Int
        /// Bounces left alone because their stored analysis still matches the file.
        public var bouncesSkipped: Int
        /// Bounces that could not be measured. Each one also appears in `failures`.
        public var bouncesFailed: Int
        public var duration: TimeInterval
        public var failures: [Failure]

        public init(
            projectsIndexed: Int = 0,
            setsParsed: Int = 0,
            setsFromCache: Int = 0,
            projectsWithMissingSamples: Int = 0,
            missingSampleCount: Int = 0,
            bouncesAnalysed: Int = 0,
            bouncesSkipped: Int = 0,
            bouncesFailed: Int = 0,
            duration: TimeInterval = 0,
            failures: [Failure] = []
        ) {
            self.projectsIndexed = projectsIndexed
            self.setsParsed = setsParsed
            self.setsFromCache = setsFromCache
            self.projectsWithMissingSamples = projectsWithMissingSamples
            self.missingSampleCount = missingSampleCount
            self.bouncesAnalysed = bouncesAnalysed
            self.bouncesSkipped = bouncesSkipped
            self.bouncesFailed = bouncesFailed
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
        var projectIDs: Set<Int64> = []
        var bouncesSeen = 0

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
            projectIDs.formUnion(try await database.library.save(inputs))
            bouncesSeen += inputs.reduce(0) { $0 + $1.bounces.count }
        }

        summary.projectsIndexed = projects.count

        let bouncesTotal = try await analyseBounces(
            projectIDs: projectIDs,
            bouncesSeen: bouncesSeen,
            projectsFound: projects.count,
            setsTotal: setsTotal,
            summary: &summary,
            progress: progress)

        let missing = try await missingSampleTotals(folderPaths: folderPaths)
        summary.projectsWithMissingSamples = missing.projects
        summary.missingSampleCount = missing.samples
        summary.duration = Date().timeIntervalSince(startedAt)

        progress(Progress(
            phase: .finished,
            projectsFound: projects.count,
            setsParsed: summary.setsParsed + summary.setsFromCache,
            setsTotal: setsTotal,
            bouncesAnalysed: summary.bouncesAnalysed + summary.bouncesFailed,
            bouncesTotal: bouncesTotal,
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
            // Read once, hash and parse from the same bytes. The parser was reading the whole file
            // anyway, so the content hash that identifies this save (DESIGN.md 4.5) is free.
            let bytes = try Data(contentsOf: job.file.url)
            let contentHash = FileHash.sha256Hex(bytes)
            let document = try ALSParser.parse(fileContents: bytes)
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
                    isBackup: job.isBackup,
                    contentHash: contentHash),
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

    // MARK: - Analysing bounces

    private struct AnalysisJob: Sendable {
        let bounceID: Int64
        let url: URL
    }

    private struct AnalysisOutcome: Sendable {
        let bounceID: Int64
        let name: String
        let analysis: StoredBounceAnalysis?
        let failure: Failure?
    }

    /// Measures the bounces of the projects just saved that have no usable stored analysis, and
    /// returns how many there were (DESIGN.md 4.9).
    ///
    /// The point of the whole exercise: an unchanged library asks the store once, gets nothing
    /// back and returns. Pressing play then costs a database read instead of a 20-second decode.
    private func analyseBounces(
        projectIDs: Set<Int64>,
        bouncesSeen: Int,
        projectsFound: Int,
        setsTotal: Int,
        summary: inout Summary,
        progress: @Sendable @escaping (Progress) -> Void
    ) async throws -> Int {
        guard let analyser = options.bounceAnalyser, !projectIDs.isEmpty else { return 0 }
        try Task.checkCancellation()

        // Scoped to this run's projects so `refreshProject` after a save in Live does not drag the
        // whole library's backlog in with it.
        let jobs = try await database.library.bouncesNeedingAnalysis()
            .filter { projectIDs.contains($0.projectID) }
            .compactMap { bounce -> AnalysisJob? in
                bounce.id.map { AnalysisJob(bounceID: $0, url: URL(fileURLWithPath: bounce.path)) }
            }
        summary.bouncesSkipped = max(0, bouncesSeen - jobs.count)
        guard !jobs.isEmpty else { return 0 }

        let store = database.library
        let buckets = max(1, options.peakBuckets)
        let setsDone = summary.setsParsed + summary.setsFromCache
        var analysed = 0
        var failed = 0
        var failures = summary.failures

        progress(Progress(
            phase: .analysingBounces,
            projectsFound: projectsFound,
            setsParsed: setsDone,
            setsTotal: setsTotal,
            bouncesAnalysed: 0,
            bouncesTotal: jobs.count,
            currentName: jobs.first?.url.lastPathComponent,
            fractionComplete: analysisFraction(0, of: jobs.count)))

        try await withThrowingTaskGroup(of: AnalysisOutcome.self) { group in
            var next = jobs.startIndex
            func addNext() {
                guard next < jobs.endIndex else { return }
                let job = jobs[next]
                next += 1
                group.addTask {
                    try Task.checkCancellation()
                    let name = job.url.lastPathComponent
                    do {
                        let hash = try FileHash.sha256Hex(contentsOf: job.url)
                        let measured = try await analyser.analyse(job.url, peakBuckets: buckets)
                        // Written here rather than back on the actor so only the tasks in flight
                        // hold an envelope: a whole library's peaks never pile up in memory.
                        let peaksPath = try store.writePeaks(measured.peaks, hash: hash)
                        var analysis = StoredBounceAnalysis(
                            hash: hash,
                            peaksPath: peaksPath,
                            sampleRate: measured.sampleRate,
                            loudness: measured.loudness)
                        // The decoder counted the frames it actually read, so its duration beats
                        // one derived from the loudness pass.
                        analysis.duration = measured.duration
                        return AnalysisOutcome(
                            bounceID: job.bounceID,
                            name: name,
                            analysis: analysis,
                            failure: nil)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        return AnalysisOutcome(
                            bounceID: job.bounceID,
                            name: name,
                            analysis: nil,
                            failure: Failure(
                                path: job.url.path(percentEncoded: false),
                                reason: Self.reason(for: error)))
                    }
                }
            }

            for _ in 0..<max(1, options.maxConcurrentAnalyses) { addNext() }

            while let outcome = try await group.next() {
                try Task.checkCancellation()
                if let analysis = outcome.analysis {
                    try await database.library.saveBounceAnalysis(analysis, bounceID: outcome.bounceID)
                    analysed += 1
                } else if let failure = outcome.failure {
                    failures.append(failure)
                    failed += 1
                }
                progress(Progress(
                    phase: .analysingBounces,
                    projectsFound: projectsFound,
                    setsParsed: setsDone,
                    setsTotal: setsTotal,
                    bouncesAnalysed: analysed + failed,
                    bouncesTotal: jobs.count,
                    currentName: outcome.name,
                    fractionComplete: analysisFraction(analysed + failed, of: jobs.count)))
                addNext()
            }
        }

        summary.bouncesAnalysed = analysed
        summary.bouncesFailed = failed
        summary.failures = failures
        return jobs.count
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

    /// The tail of the bar kept for the audio pass when an analyser is configured.
    ///
    /// A fixed share rather than a weighting of real work: how many bounces need measuring is not
    /// known until the projects have been saved, and a bar that reached 100% and then sat there
    /// for a minute is exactly the "is it hung?" the phase exists to avoid. A warm run skips from
    /// the set phases straight to 1, which takes well under a second.
    private var analysisShare: Double {
        options.bounceAnalyser == nil ? 0 : 0.4
    }

    private func fraction(_ done: Int, of total: Int) -> Double? {
        guard total > 0 else { return nil }
        return min(1, Double(done) / Double(total)) * (1 - analysisShare)
    }

    private func analysisFraction(_ done: Int, of total: Int) -> Double? {
        guard total > 0 else { return nil }
        return (1 - analysisShare) + min(1, Double(done) / Double(total)) * analysisShare
    }
}
