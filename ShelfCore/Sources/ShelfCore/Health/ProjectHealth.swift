import Foundation

/// The colour a card is drawn in, named by meaning rather than by hex.
///
/// ShelfCore never knows a colour: these map to DESIGN.md §2's danger, info, warning and muted
/// tokens in the view. `warning` is amber and *informational* — only missing samples and missing
/// plugins are allowed to be loud (principle 7).
public enum ProjectHealthTone: String, Sendable, Equatable, CaseIterable, Codable {
    case danger
    case info
    case warning
    case neutral
}

/// One project a card's action should open.
public struct ProjectHealthReference: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var name: String

    public init(id: Int64, name: String) {
        self.id = id
        self.name = name
    }
}

/// One of the five project health cards (DESIGN.md §3.3, right-hand column).
///
/// The headline number is `count` in the card's own unit — missing *files*, missing *plugins*,
/// *projects* ready to archive, duplicated *files*, projects with no bounce — and the duplicates
/// card shows `byteCount` instead. Bytes are never formatted here: the only candidate formatter is
/// locale-dependent and this target has to build on Linux, so the view renders "4.2 GB".
public struct ProjectHealthCard: Sendable, Equatable, Identifiable {
    /// Listed in the order the mockup stacks them.
    public enum Kind: String, Sendable, Equatable, CaseIterable, Codable {
        case missingSamples
        case readyToArchive
        case missingPlugins
        case duplicateSamples
        case noBounceYet

        public var title: String {
            switch self {
            case .missingSamples: "Missing samples"
            case .readyToArchive: "Ready to archive"
            case .missingPlugins: "Missing plugins"
            case .duplicateSamples: "Duplicate samples"
            case .noBounceYet: "No bounce yet"
            }
        }

        public var tone: ProjectHealthTone {
            switch self {
            case .missingSamples, .missingPlugins: .danger
            case .readyToArchive: .info
            case .duplicateSamples: .warning
            case .noBounceYet: .neutral
            }
        }

        /// The link under the card. Where it goes is the screen's business, not ShelfCore's.
        public var actionLabel: String {
            switch self {
            case .missingSamples: "Show which clips"
            case .readyToArchive: "Start archiving"
            case .missingPlugins: "Show which projects"
            case .duplicateSamples: "Review duplicates"
            case .noBounceYet: "Show projects"
            }
        }
    }

    public var kind: Kind
    public var count: Int
    /// Reclaimable space. Only the duplicates card has one.
    public var byteCount: Int64?
    /// The projects behind the card, for the action. Capped for cards that only need examples.
    public var projects: [ProjectHealthReference]
    /// How many projects the card is about, which can exceed `projects.count`.
    public var projectCount: Int
    /// Names the detail sentence quotes: a sample file name, or "plugin (project)".
    public var examples: [String]

    public var id: String { kind.rawValue }
    public var title: String { kind.title }
    public var tone: ProjectHealthTone { kind.tone }
    public var actionLabel: String { kind.actionLabel }
    public var isEmpty: Bool { count == 0 }

    public init(
        kind: Kind,
        count: Int,
        byteCount: Int64? = nil,
        projects: [ProjectHealthReference] = [],
        projectCount: Int? = nil,
        examples: [String] = []
    ) {
        self.kind = kind
        self.count = count
        self.byteCount = byteCount
        self.projects = projects
        self.projectCount = projectCount ?? projects.count
        self.examples = examples
    }

    /// A card with nothing to report, for a screen that would rather grey out all five than
    /// reflow the column.
    public static func empty(_ kind: Kind) -> ProjectHealthCard {
        ProjectHealthCard(kind: kind, count: 0)
    }

    /// The headline, for every card whose number is not a size. Nil for duplicates, whose
    /// headline is `byteCount` and can only be formatted by the view.
    public var countText: String? {
        byteCount == nil ? String(count) : nil
    }

    /// The sentence under the title, as worded in `design/source/Backups.dc.html`.
    public var detail: String {
        switch kind {
        case .missingSamples:
            let subject = projectCount == 1
                ? (projects.first?.name ?? "1 project")
                : "\(projectCount) projects"
            let fileWord = count == 1 ? "file" : "files"
            let example = examples.first.map {
                count == 1 ? " (\"\($0)\")" : " (e.g. \"\($0)\")"
            } ?? ""
            let setWord = projectCount == 1 ? "set" : "sets"
            let them = count == 1 ? "it" : "them"
            return "\(subject) can't find \(count) \(fileWord)\(example). "
                + "Open the \(setWord) in Live to locate \(them)."

        case .readyToArchive:
            let projectWord = count == 1 ? "finished project hasn't" : "finished projects haven't"
            return "\(count) \(projectWord) been collected and archived yet."

        case .missingPlugins:
            let verb = count == 1 ? "isn't" : "aren't"
            let named = Self.sentenceList(examples, remainder: count - examples.count)
            return "\(named) \(verb) installed on this Mac."

        case .duplicateSamples:
            let files = count == 1 ? "The same file is" : "The same \(count) files are"
            let folderWord = projectCount == 1 ? "project folder" : "project folders"
            return "\(files) copied across \(projectCount) \(folderWord)."

        case .noBounceYet:
            let subject = count == 1 ? "1 project has" : "\(count) projects have"
            let they = count == 1 ? "it" : "they"
            return "\(subject) no exported audio, so \(they) can't be previewed."
        }
    }

    /// "RC-20 Retro Color (Night Bus Home), Ozone 9 (Lowlands) and 3 others"
    static func sentenceList(_ items: [String], remainder: Int) -> String {
        var parts = items
        if remainder > 0 {
            parts.append("\(remainder) \(remainder == 1 ? "other" : "others")")
        }
        guard let last = parts.last else { return "" }
        guard parts.count > 1 else { return last }
        return parts.dropLast().joined(separator: ", ") + " and " + last
    }
}

/// The health column. A card with nothing to say is left out rather than shown as a zero.
public struct ProjectHealthReport: Sendable, Equatable {
    public var cards: [ProjectHealthCard]

    public init(cards: [ProjectHealthCard] = []) {
        self.cards = cards
    }

    public static let empty = ProjectHealthReport()

    public var isEmpty: Bool { cards.isEmpty }

    public func card(_ kind: ProjectHealthCard.Kind) -> ProjectHealthCard? {
        cards.first { $0.kind == kind }
    }

    /// All five in the mockup's order, the absent ones as empty cards, for a screen that wants a
    /// column whose height never changes.
    public var allCards: [ProjectHealthCard] {
        ProjectHealthCard.Kind.allCases.map { card($0) ?? .empty($0) }
    }
}

/// Builds the health column out of what Phase 1 already knows.
///
/// Four of the five cards are re-reads: `LibraryStore.projectSummaries()` carries the missing
/// sample count, the bounce count and the status of every project, and the Plugins screen's
/// summary already decided which plugins are missing. Only duplicates are new work, and even that
/// is a query over `sample_ref` — no card is ever a reason to touch the disk (principle 5).
///
/// **Archived projects are left out of all four.** Their folder is in the Bin and their samples
/// are in the zip (DESIGN.md §3.1, §6.5), so "missing samples" or "no bounce yet" would be an
/// instruction the user cannot act on.
public enum ProjectHealthBuilder {
    public static func build(
        projects: [LibraryStore.ProjectSummary],
        missingSampleNames: [Int64: [String]] = [:],
        plugins: PluginLibrarySummary? = nil,
        duplicates: DuplicateSampleReport? = nil
    ) -> ProjectHealthReport {
        let live = projects.filter { !$0.project.archived && $0.project.status != .archived }
        let cards = [
            missingSamplesCard(live, names: missingSampleNames),
            readyToArchiveCard(live),
            missingPluginsCard(plugins),
            duplicateSamplesCard(duplicates),
            noBounceCard(live),
        ]
        return ProjectHealthReport(cards: cards.compactMap { $0 })
    }

    /// The example is taken from the first affected project, and `projectSummaries()` orders by
    /// last modified, so the card quotes the set the user was working in most recently.
    private static func missingSamplesCard(
        _ projects: [LibraryStore.ProjectSummary],
        names: [Int64: [String]]
    ) -> ProjectHealthCard? {
        let affected = projects.filter { $0.missingSampleCount > 0 }
        guard !affected.isEmpty else { return nil }
        let example = affected.first?.project.id.flatMap { names[$0] }?.first
        return ProjectHealthCard(
            kind: .missingSamples,
            count: affected.reduce(0) { $0 + $1.missingSampleCount },
            projects: references(affected),
            projectCount: affected.count,
            examples: [example].compactMap { $0 })
    }

    /// DESIGN.md §3.6: finished projects that have not been archived yet.
    private static func readyToArchiveCard(
        _ projects: [LibraryStore.ProjectSummary]
    ) -> ProjectHealthCard? {
        let ready = projects.filter { $0.project.status == .finished }
        guard !ready.isEmpty else { return nil }
        return ProjectHealthCard(kind: .readyToArchive, count: ready.count, projects: references(ready))
    }

    /// Nil when no plugin scan has run: "not installed" without having looked is a false
    /// positive, and DESIGN.md §4.7 prefers showing nothing (see also `PluginStatus.unknown`).
    private static func missingPluginsCard(_ plugins: PluginLibrarySummary?) -> ProjectHealthCard? {
        guard let plugins else { return nil }
        let missing = plugins.rows.filter { $0.isUsed && $0.status == .missing }
        guard !missing.isEmpty else { return nil }

        var seen = Set<Int64>()
        var affected: [ProjectHealthReference] = []
        for row in missing {
            for project in row.projects {
                // The Plugins screen keys projects by string id; one that is not a row id has
                // nothing to open, but it still names the project in the sentence below.
                guard let id = Int64(project.id), seen.insert(id).inserted else { continue }
                affected.append(ProjectHealthReference(id: id, name: project.name))
            }
        }

        let examples = missing.prefix(2).map { row -> String in
            guard let project = row.projects.first?.name else { return row.name }
            return "\(row.name) (\(project))"
        }
        return ProjectHealthCard(
            kind: .missingPlugins,
            count: missing.count,
            projects: affected,
            projectCount: affected.count,
            examples: Array(examples))
    }

    private static func duplicateSamplesCard(_ duplicates: DuplicateSampleReport?) -> ProjectHealthCard? {
        guard let duplicates, duplicates.meetsCardThreshold, !duplicates.groups.isEmpty else {
            return nil
        }
        var seen = Set<Int64>()
        var holding: [ProjectHealthReference] = []
        for group in duplicates.groups {
            for copy in group.copies {
                guard let id = copy.projectID, seen.insert(id).inserted else { continue }
                holding.append(ProjectHealthReference(id: id, name: copy.projectName))
            }
        }
        return ProjectHealthCard(
            kind: .duplicateSamples,
            count: duplicates.fileCount,
            byteCount: duplicates.reclaimableBytes,
            projects: holding,
            // Folders, not rows: a copy whose folder has no project row still takes up space.
            projectCount: duplicates.projectFolderCount)
    }

    private static func noBounceCard(
        _ projects: [LibraryStore.ProjectSummary]
    ) -> ProjectHealthCard? {
        let silent = projects.filter { $0.bounceCount == 0 }
        guard !silent.isEmpty else { return nil }
        return ProjectHealthCard(kind: .noBounceYet, count: silent.count, projects: references(silent))
    }

    private static func references(
        _ projects: [LibraryStore.ProjectSummary]
    ) -> [ProjectHealthReference] {
        projects.compactMap { summary in
            summary.project.id.map { ProjectHealthReference(id: $0, name: summary.project.displayName) }
        }
    }
}

/// Assembles the health column from the database.
///
/// The plugin summary is passed in rather than read: deciding that a plugin is missing needs a
/// scan of this Mac's plugin folders, which lives in ShelfPlatform and so can only be done by the
/// app. Without it the missing-plugins card is simply absent.
public struct ProjectHealthReader: Sendable {
    public let database: ShelfDatabase

    public init(database: ShelfDatabase) {
        self.database = database
    }

    public func report(
        plugins: PluginLibrarySummary? = nil,
        duplicateOptions: DuplicateSampleOptions = .default
    ) async throws -> ProjectHealthReport {
        let library = database.library
        let projects = try await library.projectSummaries()

        // Only the project the card quotes needs its file names read; the rest already have a
        // count from `projectSummaries()`.
        var names: [Int64: [String]] = [:]
        let example = projects.first {
            !$0.project.archived && $0.project.status != .archived && $0.missingSampleCount > 0
        }
        if let id = example?.project.id {
            names[id] = try await library.missingSamples(projectID: id).compactMap(Self.fileName)
        }

        let duplicates = try await DuplicateSampleFinder.find(in: database, options: duplicateOptions)
        return ProjectHealthBuilder.build(
            projects: projects,
            missingSampleNames: names,
            plugins: plugins,
            duplicates: duplicates)
    }

    /// A missing sample has no resolved path, so the name comes from whatever the `.als` recorded.
    static func fileName(_ sample: SampleRefRecord) -> String? {
        for candidate in [sample.path, sample.relativePath] {
            guard let candidate, !candidate.isEmpty else { continue }
            let name = PathKey.lastComponent(of: PathKey.normalise(candidate))
            if !name.isEmpty { return name }
        }
        return nil
    }
}
