import Foundation
import Observation
import ShelfCore
import ShelfPlatform

/// The one piece of state every screen reads.
///
/// It owns the database handle, the current navigation, the indexed library and the scan. Every
/// database call is `await`ed, and the scan itself runs inside `LibraryIndexer`, so nothing here
/// ever blocks the main actor.
@MainActor
@Observable
final class AppModel {
    // MARK: - Dependencies

    /// For anything the typed helpers below do not cover: `database.userData`,
    /// `database.library`, `database.settings`.
    let database: ShelfDatabase

    private let indexer: any LibraryIndexing
    private let watcher: LibraryWatcher
    private let fileManager: FileManager
    private let sweepInterval: Duration

    // MARK: - Navigation

    var selectedTab: ShelfTab = .library
    var libraryFilter: LibraryFilter = .allProjects
    var searchText: String = ""
    /// Bumped to ask the toolbar's search field to take focus (`/`, and Edit ▸ Find).
    ///
    /// A counter rather than a flag because the request has to fire again when the field already
    /// has focus but the user pressed the key anyway, and because nothing has to reset it. The
    /// field owns its own `@FocusState`; this is how something outside the field asks for it
    /// without the field having to hand its focus binding out (GitHub #8).
    private(set) var searchFocusRequests = 0
    /// The row highlighted in the library table, which drives the detail panel.
    var selectedProjectID: Int64?
    /// Non-nil while the full project page is showing instead of the library table.
    private(set) var openProjectID: Int64?
    /// The project the Archive screen's queue has selected. Held here rather than in the screen
    /// so the project page's **Archive…** can choose one before switching tabs (GitHub #48).
    var archiveSelection: Int64?

    // MARK: - Library

    private(set) var projects: [LibraryStore.ProjectSummary] = []
    /// What the Library's BACKUP column shows, per project (DESIGN.md §3.1, GitHub #59).
    ///
    /// Kept beside `projects` and refreshed with them, because it answers a question about those
    /// same rows and the table draws it per row — a per-row read would be 200 queries to render a
    /// table. Empty until the first reload, which the column shows as a dash rather than as
    /// "Never": not yet asked is not the same as never backed up.
    private(set) var backupFacts: [Int64: ProjectBackupFacts] = [:]

    /// How wide the Library's content area is, measured by the screen itself (GitHub #2).
    ///
    /// On `AppModel` rather than in `LibraryScreen` because the *window toolbar* has to react to
    /// it: search moves out of the toolbar and into the filter bar when the window is narrow, and
    /// the toolbar is attached in `RootView`, outside any screen. Zero until the first layout pass.
    private(set) var libraryContentWidth: CGFloat = 0

    func setLibraryContentWidth(_ width: CGFloat) {
        guard abs(libraryContentWidth - width) > 0.5 else { return }
        libraryContentWidth = width
    }

    /// Whether the Library is too narrow for the sidebar, table and detail panel together.
    var libraryIsNarrow: Bool {
        LibraryLayout.collapsesDetailPanel(contentWidth: libraryContentWidth)
    }

    /// Set when the user asks for the detail panel on a narrow window. Reset by widening it, so
    /// the toggle never lingers as a hidden mode once there is room for the panel anyway.
    var showsDetailPanelWhenNarrow = false

    private(set) var statusCounts: [ProjectStatus: Int] = [:]
    private(set) var tags: [TagCount] = []
    private(set) var libraryFolders: [LibraryFolderRecord] = []
    /// Nil until the installed-plugin scan has been read; screens should treat that as
    /// "not known yet" rather than "nothing is missing".
    private(set) var pluginAvailability: PluginAvailability?
    private(set) var missingPluginProjectIDs: Set<Int64> = []

    /// False until the first read of the database finishes. Screens show a loading state, not
    /// an empty one, while it is false.
    private(set) var isLoaded = false
    private(set) var loadFailure: String?

    // MARK: - Scanning

    private(set) var scan = ScanState()
    private(set) var lastScanSummary: LibraryIndexSummary?
    private(set) var lastScanFinishedAt: Date?
    /// Surfaced in the toolbar rather than swallowed. Cleared by `dismissFailures()`.
    private(set) var failures: [LibraryIndexFailure] = []
    private(set) var isWatchingFolders = false

    private var scanTask: Task<Void, Never>?
    private var projectRefreshTask: Task<Void, Never>?
    /// The newest note text per project, waiting to be written. See `scheduleNotesSave`.
    private var pendingNotes: [Int64: String] = [:]
    private var notesDrain: Task<Void, Never>?
    private var pluginTask: Task<Void, Never>?
    private var sweepTask: Task<Void, Never>?
    private var pendingProjectRefreshes: Set<String> = []
    private var pluginNamesByProject: [Int64: [String]] = [:]
    /// The last queued write per project, so the next one can wait for it (GitHub #63).
    private var writeQueues: [Int64: Task<Void, Never>] = [:]
    private var hasStarted = false

    /// A backstop for whatever FSEvents misses — a network volume, a dropped event. Minutes,
    /// not seconds: the watcher does the real work and this only has to catch the gaps.
    static let defaultSweepInterval: Duration = .seconds(15 * 60)

    // MARK: - Init

    init(
        database: ShelfDatabase,
        indexer: any LibraryIndexing,
        watcher: LibraryWatcher = LibraryWatcher(),
        fileManager: FileManager = .default,
        sweepInterval: Duration = AppModel.defaultSweepInterval
    ) {
        self.database = database
        self.indexer = indexer
        self.watcher = watcher
        self.fileManager = fileManager
        self.sweepInterval = sweepInterval
    }

    /// For previews and screen development: an in-memory-ish model with no indexer behind it.
    static func preview(
        projects: [LibraryStore.ProjectSummary] = [],
        libraryFolders: [LibraryFolderRecord] = [],
        database: ShelfDatabase
    ) -> AppModel {
        let model = AppModel(database: database, indexer: StubLibraryIndexer())
        model.projects = projects
        model.libraryFolders = libraryFolders
        model.statusCounts = Dictionary(
            grouping: projects, by: { $0.project.status }
        ).mapValues(\.count)
        model.isLoaded = true
        return model
    }

    // MARK: - Lifecycle

    /// Called from the window. Loads the database, starts folder watching, looks for audio
    /// exported while Shelf was closed, and arms the periodic backstop. Idempotent: the window
    /// can be closed and reopened while Shelf keeps running in the menu bar.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        await reload()
        await startWatchingIfEnabled()

        // Every launch looks for new bounces, not only the first one: the user exports while
        // Shelf is closed. An unchanged library costs a directory walk, because a set whose
        // size and modification time match is never re-read and a bounce whose size and
        // modification time match is never re-measured.
        rescan()
        startPeriodicSweep()
    }

    /// Call at quit so the next launch can replay what changed in the meantime.
    func shutDown() async {
        // Before anything else: a note typed a moment ago must not be lost to the quit.
        await flushPendingNotes()
        scanTask?.cancel()
        sweepTask?.cancel()
        sweepTask = nil
        if let token = watcher.resumeToken() {
            try? await database.settings.setValue(token, for: AppSettingsKeys.watcherResumeToken)
        }
        watcher.stop()
        isWatchingFolders = false
    }

    // MARK: - Reading

    func reload() async {
        let library = database.library
        let userData = database.userData
        let settings = database.settings
        do {
            async let summaries = library.projectSummaries()
            async let counts = library.statusCounts()
            async let folders = library.libraryFolders()
            async let allTags = userData.allTags()
            async let scannedAt = settings.value(for: AppSettingsKeys.lastScanFinishedAt)
            async let facts = ProjectBackupFactsReader(database: database).facts()

            projects = try await summaries
            backupFacts = Dictionary(
                try await facts.map { ($0.projectID, $0) },
                uniquingKeysWith: { first, _ in first })
            statusCounts = try await counts
            libraryFolders = try await folders
            tags = try await allTags
            lastScanFinishedAt = try await scannedAt.map(Date.init(timeIntervalSince1970:))
            loadFailure = nil
            isLoaded = true
        } catch {
            loadFailure = error.localizedDescription
            isLoaded = true
        }

        watcher.setProjectFolders(projects.map(\.project.folderPath))
        reloadPluginAvailability()
    }

    /// The column's state for one row, or nil before the first reload has answered.
    func backupState(projectID: Int64) -> BackupChangeState? {
        backupFacts[projectID]?.changeState
    }

    /// The N in §3.1's "Back up N changed". Nil until the facts are in, so the button reads
    /// "Back up" rather than claiming zero projects need it.
    var changedProjectCount: Int? {
        guard !backupFacts.isEmpty else { return nil }
        return BackupSchedule.changedCount(Array(backupFacts.values))
    }

    private func reloadPluginAvailability() {
        pluginTask?.cancel()
        let snapshot = projects
        pluginTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let library = database.library
            guard let installed = try? await library.installedPlugins() else { return }
            let availability = PluginAvailability(installed: installed)
            guard availability.hasInstalledPlugins else {
                pluginAvailability = availability
                missingPluginProjectIDs = []
                return
            }

            var missing: Set<Int64> = []
            var names: [Int64: [String]] = [:]
            for summary in snapshot {
                if Task.isCancelled { return }
                guard let id = summary.project.id, let setID = summary.currentSet?.id else { continue }
                guard let uses = try? await library.pluginUses(setID: setID) else { continue }
                names[id] = uses.map(\.name)
                if uses.contains(where: { !availability.isInstalled($0) }) {
                    missing.insert(id)
                }
            }
            if Task.isCancelled { return }
            pluginAvailability = availability
            missingPluginProjectIDs = missing
            pluginNamesByProject = names
        }
    }

    // MARK: - Derived library state

    /// No library folders yet: the window shows the first-run invitation, not an empty table.
    var needsFirstRunSetup: Bool { isLoaded && libraryFolders.isEmpty }

    var projectCount: Int { projects.count }

    var missingSampleProjectIDs: Set<Int64> {
        Set(projects.filter { $0.missingSampleCount > 0 }.compactMap(\.project.id))
    }

    var missingSampleCount: Int {
        projects.reduce(0) { $0 + $1.missingSampleCount }
    }

    /// Finished but not archived yet (DESIGN.md §3.6).
    var readyToArchiveProjectIDs: Set<Int64> {
        Set(projects.filter { $0.project.status == .finished && !$0.project.archived }
            .compactMap(\.project.id))
    }

    /// Nil means "not knowable yet" — a Phase 2 group, or a count still being computed.
    func count(for filter: LibraryFilter) -> Int? {
        switch filter {
        case .allProjects:
            return projects.count
        case let .status(status):
            return statusCounts[status] ?? 0
        case let .tag(tag):
            return tags.first { $0.tag == tag }?.projectCount ?? 0
        case let .needsAttention(group):
            switch group {
            case .missingSamples: return missingSampleProjectIDs.count
            case .missingPlugins: return pluginAvailability == nil ? nil : missingPluginProjectIDs.count
            case .changedSinceBackup: return nil
            case .readyToArchive: return readyToArchiveProjectIDs.count
            }
        }
    }

    /// Everything the sidebar offers, in the order DESIGN.md §3.1 lists it.
    var sidebarStatuses: [ProjectStatus] { ProjectStatus.allCases }

    /// The library table's rows: the sidebar selection narrowed by the header search. Chips and
    /// sorting are the Library screen's own state and are applied on top of this.
    var visibleProjects: [LibraryStore.ProjectSummary] {
        let byFilter = projects.filter { matches(libraryFilter, $0) }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return byFilter }
        return byFilter.filter { matches(query: query, $0) }
    }

    var selectedProject: LibraryStore.ProjectSummary? {
        selectedProjectID.flatMap { project(id: $0) }
    }

    /// The project whose full page is showing, if any.
    var openedProject: LibraryStore.ProjectSummary? {
        openProjectID.flatMap { project(id: $0) }
    }

    func project(id: Int64) -> LibraryStore.ProjectSummary? {
        projects.first { $0.project.id == id }
    }

    func isMissingPlugins(_ summary: LibraryStore.ProjectSummary) -> Bool {
        guard let id = summary.project.id else { return false }
        return missingPluginProjectIDs.contains(id)
    }

    private func matches(_ filter: LibraryFilter, _ summary: LibraryStore.ProjectSummary) -> Bool {
        switch filter {
        case .allProjects:
            return true
        case let .status(status):
            return summary.project.status == status
        case let .tag(tag):
            return summary.tags.contains(tag)
        case let .needsAttention(group):
            guard let id = summary.project.id else { return false }
            switch group {
            case .missingSamples: return summary.missingSampleCount > 0
            case .missingPlugins: return missingPluginProjectIDs.contains(id)
            case .changedSinceBackup: return false
            case .readyToArchive: return readyToArchiveProjectIDs.contains(id)
            }
        }
    }

    /// Covers project name, folder path, notes, tags and plugin names. Sample-name search
    /// (DESIGN.md §3.1) needs a query ShelfCore does not expose yet.
    private func matches(query: String, _ summary: LibraryStore.ProjectSummary) -> Bool {
        let needle = query.lowercased()
        if summary.project.displayName.lowercased().contains(needle) { return true }
        if summary.project.folderPath.lowercased().contains(needle) { return true }
        if summary.project.notes.lowercased().contains(needle) { return true }
        if summary.tags.contains(where: { $0.lowercased().contains(needle) }) { return true }
        if let id = summary.project.id,
           let names = pluginNamesByProject[id],
           names.contains(where: { $0.lowercased().contains(needle) }) {
            return true
        }
        return false
    }

    // MARK: - Navigation actions

    func select(_ filter: LibraryFilter) {
        libraryFilter = filter
        openProjectID = nil
        if let selectedProjectID, project(id: selectedProjectID) == nil {
            self.selectedProjectID = nil
        }
    }

    func openProject(id: Int64) {
        selectedProjectID = id
        openProjectID = id
        selectedTab = .library
    }

    func closeProject() {
        openProjectID = nil
    }

    /// Asks the toolbar's search field for focus, switching to the Library first: the field is in
    /// the window toolbar and so is on screen everywhere, but searching while Settings is showing
    /// would put results behind the pane the user is looking at.
    func focusSearch() {
        selectedTab = .library
        openProjectID = nil
        searchFocusRequests += 1
    }

    /// Hands a project to the Archive screen's queue and goes there (GitHub #48).
    ///
    /// **Archive… navigates, it does not archive.** The wizard is where the options and the
    /// confirmation live (DESIGN.md §6), and a button on the project page that started rewriting
    /// sets without showing either would be the wrong thing for the riskiest action in the app.
    func archiveProject(id: Int64) {
        archiveSelection = id
        openProjectID = nil
        selectedTab = .archive
    }

    func show(_ tab: ShelfTab) {
        selectedTab = tab
    }

    // MARK: - Scanning

    var canScan: Bool { !libraryFolders.isEmpty && !scan.isRunning }

    func rescan() {
        guard !scan.isRunning else { return }
        let roots = libraryFolders.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        guard !roots.isEmpty else { return }

        scan.begin()
        failures = []
        scanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await runScan(roots: roots)
        }
    }

    func cancelScan() {
        scanTask?.cancel()
    }

    // MARK: - Periodic sweep

    private func startPeriodicSweep() {
        sweepTask?.cancel()
        sweepTask = Task { @MainActor [weak self, sweepInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: sweepInterval)
                guard !Task.isCancelled, let self else { return }
                sweepForNewAudio()
            }
        }
    }

    /// The backstop pass, skipped outright while anything is already scanning: the point is to
    /// catch an event the watcher never saw, not to queue work behind a run that is about to
    /// find the same files.
    func sweepForNewAudio() {
        guard !scan.isBusy, !libraryFolders.isEmpty else { return }
        rescan()
    }

    private func runScan(roots: [URL]) async {
        let options = await scanOptions()
        let (stream, continuation) = AsyncStream<LibraryIndexProgress>.makeStream(
            bufferingPolicy: .bufferingNewest(1))

        // bufferingNewest(1) on purpose: the UI only ever needs the latest progress, and a
        // 593-set scan reports far more often than a window can draw.
        let pump = Task { @MainActor [weak self] in
            for await progress in stream {
                self?.scan.apply(progress)
            }
        }

        do {
            let summary = try await indexer.refresh(roots: roots, options: options) { progress in
                continuation.yield(progress)
            }
            continuation.finish()
            await pump.value

            lastScanSummary = summary
            failures = summary.failures
            scan.finish()
            await recordScanFinished()
            await reload()
            await startWatchingIfEnabled()
        } catch is CancellationError {
            continuation.finish()
            await pump.value
            scan.finish()
            await reload()
        } catch {
            continuation.finish()
            await pump.value
            scan.finish(error: error.localizedDescription)
            failures.append(LibraryIndexFailure(path: nil, message: error.localizedDescription))
            await reload()
        }
    }

    private func scanOptions() async -> LibraryIndexOptions {
        let settings = database.settings
        var options = LibraryIndexOptions()
        options.userLibraryRoot = await resolvedUserLibraryRoot()
        options.excludesPackLibraries =
            !((try? await settings.value(for: AppSettingsKeys.includePackLibraries)) ?? false)
        options.parsesBackups =
            !((try? await settings.value(for: SettingsKeys.skipLiveBackupFolders)) ?? true)
        return options
    }

    private func resolvedUserLibraryRoot() async -> URL? {
        let stored = try? await database.settings.value(for: SettingsKeys.userLibraryPath)
        if let path = stored, !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        let conventional = AppModel.defaultUserLibraryURL
        return fileManager.fileExists(atPath: conventional.path) ? conventional : nil
    }

    private func recordScanFinished() async {
        let now = Date()
        lastScanFinishedAt = now
        try? await database.settings.setValue(
            now.timeIntervalSince1970, for: AppSettingsKeys.lastScanFinishedAt)
    }

    func dismissFailures() {
        failures = []
    }

    // MARK: - Watching

    private func startWatchingIfEnabled() async {
        let enabled = (try? await database.settings.value(for: SettingsKeys.watchLibraryFolders)) ?? true
        guard enabled, !libraryFolders.isEmpty else {
            watcher.stop()
            isWatchingFolders = false
            return
        }

        let token = try? await database.settings.value(for: AppSettingsKeys.watcherResumeToken)
        let roots = libraryFolders.map { URL(fileURLWithPath: $0.path, isDirectory: true) }
        watcher.setProjectFolders(projects.map(\.project.folderPath))

        let callbacks = LibraryWatcher.Callbacks(
            projectsChanged: { [weak self] folders in
                self?.scheduleRefresh(folders: folders)
            },
            fullRescanNeeded: { [weak self] in
                self?.rescan()
            })

        do {
            let resumption = try watcher.start(roots: roots, resuming: token ?? nil, callbacks: callbacks)
            isWatchingFolders = watcher.isWatching
            if resumption == .fullRescanRequired, lastScanFinishedAt != nil {
                rescan()
            }
        } catch {
            isWatchingFolders = false
            failures.append(LibraryIndexFailure(
                path: nil,
                message: "Could not watch your library folders: \(error.localizedDescription)"))
        }
    }

    /// Re-stats the folders FSEvents flagged. The paths are hints only: a folder that has gone
    /// away is handled by the indexer, never by opening anything here.
    ///
    /// Internal rather than private so a test can drive exactly what the watcher delivers.
    func scheduleRefresh(folders: [String]) {
        pendingProjectRefreshes.formUnion(folders)
        guard projectRefreshTask == nil else { return }
        projectRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !pendingProjectRefreshes.isEmpty {
                let batch = pendingProjectRefreshes
                pendingProjectRefreshes.removeAll()
                let options = await scanOptions()
                scan.updatingProjectCount += batch.count
                for folder in batch.sorted() {
                    do {
                        try await indexer.refreshProject(
                            at: URL(fileURLWithPath: folder, isDirectory: true),
                            options: options)
                    } catch is CancellationError {
                        // Leave it: the next save, or the next full scan, picks it up.
                    } catch {
                        failures.append(LibraryIndexFailure(
                            path: folder, message: error.localizedDescription))
                    }
                    scan.updatingProjectCount = max(0, scan.updatingProjectCount - 1)
                }
                await reload()
            }
            projectRefreshTask = nil
        }
    }

    /// Re-reads one project now, for "I just changed something" actions.
    func refreshProject(id: Int64) {
        guard let summary = project(id: id) else { return }
        scheduleRefresh(folders: [summary.project.folderPath])
    }

    // MARK: - Library folders

    static var defaultLibraryURL: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Music/Ableton", isDirectory: true)
    }

    static var defaultUserLibraryURL: URL {
        defaultLibraryURL.appendingPathComponent("User Library", isDirectory: true)
    }

    var defaultLibraryFolderExists: Bool {
        fileManager.fileExists(atPath: AppModel.defaultLibraryURL.path)
    }

    /// The app is not sandboxed (DESIGN.md §2), so a plain path is enough: no bookmark.
    func addLibraryFolder(_ url: URL) async {
        do {
            try await database.library.addLibraryFolder(path: url.standardizedFileURL.path)
            await reload()
            await startWatchingIfEnabled()
            rescan()
        } catch {
            failures.append(LibraryIndexFailure(
                path: url.path,
                message: "Could not add that folder: \(error.localizedDescription)"))
        }
    }

    func removeLibraryFolder(id: Int64) async {
        do {
            try await database.library.removeLibraryFolder(id: id)
            await reload()
            await startWatchingIfEnabled()
        } catch {
            failures.append(LibraryIndexFailure(path: nil, message: error.localizedDescription))
        }
    }

    // MARK: - User data

    func setStatus(_ status: ProjectStatus, projectID: Int64) async {
        await mutate(projectID: projectID) { store in
            try await store.setStatus(status, projectID: projectID)
        } apply: { summary in
            summary.project.status = status
        }
        statusCounts = (try? await database.library.statusCounts()) ?? statusCounts
    }

    func setRating(_ rating: Int?, projectID: Int64) async {
        await mutate(projectID: projectID) { store in
            try await store.setRating(rating, projectID: projectID)
        } apply: { summary in
            summary.project.rating = rating
        }
    }

    func setNotes(_ notes: String, projectID: Int64) async {
        await mutate(projectID: projectID) { store in
            try await store.setNotes(notes, projectID: projectID)
        } apply: { summary in
            summary.project.notes = notes
        }
    }

    /// What a notes field should call as the user types.
    ///
    /// `onChange` fires once per keystroke, and spawning an unordered `Task` per keystroke means
    /// the write for "…dro" can land *after* the write for "…drop": last to land wins rather than
    /// last typed, and the note is silently truncated. A UI test caught exactly that.
    ///
    /// This coalesces instead. The latest text per project is held, and one drain task writes
    /// them one at a time, so the value that reaches the database is always the newest and the
    /// writes never overlap. Deliberately not a debounce: there is no delay to lose if the app
    /// quits a moment after the last keystroke.
    func scheduleNotesSave(_ notes: String, projectID: Int64) {
        pendingNotes[projectID] = notes
        guard notesDrain == nil else { return }
        notesDrain = Task { @MainActor [weak self] in
            defer { self?.notesDrain = nil }
            while let next = self?.pendingNotes.popFirst() {
                await self?.setNotes(next.value, projectID: next.key)
            }
        }
    }

    /// Waits for any in-flight notes write. Worth calling before the app goes away.
    func flushPendingNotes() async {
        await notesDrain?.value
    }

    func addTag(_ tag: String, projectID: Int64) async {
        let cleaned = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard !cleaned.isEmpty else { return }
        await mutate(projectID: projectID) { store in
            try await store.addTag(cleaned, projectID: projectID)
        } apply: { summary in
            if !summary.tags.contains(cleaned) {
                summary.tags = (summary.tags + [cleaned]).sorted()
            }
        }
        tags = (try? await database.userData.allTags()) ?? tags
    }

    func removeTag(_ tag: String, projectID: Int64) async {
        await mutate(projectID: projectID) { store in
            try await store.removeTag(tag, projectID: projectID)
        } apply: { summary in
            summary.tags.removeAll { $0 == tag }
        }
        tags = (try? await database.userData.allTags()) ?? tags
    }

    /// Runs `operation` after everything already queued for this project, in the order the calls
    /// arrived (GitHub #63).
    ///
    /// **Synchronous on purpose.** The views used to wrap each change in its own detached `Task`,
    /// which meant two quick changes raced: click the fourth star then the fifth and the database
    /// could keep **4**, because nothing ordered the two writes. Chaining inside the write itself
    /// would not have fixed that — a detached task can start in either order, so by the time the
    /// write ran the order was already lost. The order has to be captured where the user acted,
    /// which is here, synchronously on the main actor, before any suspension.
    ///
    /// A rating is one of the few things a rescan cannot rebuild (DESIGN.md §3.2), so losing one
    /// to a race is losing user data — and silently, because the UI shows the value it last drew.
    ///
    /// Not collapsed to "last value wins": that would suit a rating but not a tag, where add and
    /// remove are distinct operations rather than overwrites of one field.
    func enqueueWrite(projectID: Int64, _ operation: @escaping @MainActor () async -> Void) {
        let previous = writeQueues[projectID]
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        writeQueues[projectID] = task
        // Drop the chain once it drains, so a long-lived library does not accumulate one finished
        // task per project touched.
        Task { @MainActor [weak self] in
            await task.value
            guard let self, writeQueues[projectID] == task else { return }
            writeQueues[projectID] = nil
        }
    }

    /// Waits for every queued write to land. For tests, and for quit.
    func drainPendingWrites() async {
        for task in writeQueues.values { await task.value }
    }

    private func mutate(
        projectID: Int64,
        write: (UserDataStore) async throws -> Void,
        apply: (inout LibraryStore.ProjectSummary) -> Void
    ) async {
        do {
            try await write(database.userData)
            if let index = projects.firstIndex(where: { $0.project.id == projectID }) {
                apply(&projects[index])
            }
        } catch {
            failures.append(LibraryIndexFailure(path: nil, message: error.localizedDescription))
        }
    }
}
