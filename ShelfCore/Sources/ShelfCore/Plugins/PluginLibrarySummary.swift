import Foundation

/// One project that uses a plugin, with the tracks it sits on.
public struct PluginProjectReference: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var trackNames: [String]
    public var instanceCount: Int
    public var lastModified: Date?

    public init(
        id: String,
        name: String,
        trackNames: [String] = [],
        instanceCount: Int = 0,
        lastModified: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.trackNames = trackNames
        self.instanceCount = instanceCount
        self.lastModified = lastModified
    }

    /// "Pad, Vox chop, Master" — the UI wraps this in parentheses after the name.
    public var trackListDisplay: String { trackNames.joined(separator: ", ") }
}

/// One row of the Plugins table: a *product*, not a bundle. The AU and the VST3 of
/// the same plugin collapse into one row, which is why the Formats column lists
/// several formats.
public struct PluginRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var maker: String?
    public var kind: PluginKind
    public var status: PluginStatus
    public var matchKind: PluginMatchKind
    /// Formats the sets actually ask for. Empty for an installed-but-never-used row.
    public var usedFormats: [ALSPluginFormat]
    /// Formats found on this Mac. Empty when nothing matched, which the Formats
    /// column renders as "—".
    public var installedFormats: [ALSPluginFormat]
    public var projects: [PluginProjectReference]
    public var instanceCount: Int
    public var lastUsed: Date?
    public var installedVersions: [String]
    public var bundlePaths: [String]
    /// Why this row is amber, when it is. Already phrased for display.
    public var note: String?
    /// Live could not load the plugin when at least one of these sets was saved.
    public var wasPlaceholderInSomeSet: Bool
    public var usesMainTrack: Bool

    public init(
        id: String,
        name: String,
        maker: String? = nil,
        kind: PluginKind = .unknown,
        status: PluginStatus,
        matchKind: PluginMatchKind = .none,
        usedFormats: [ALSPluginFormat] = [],
        installedFormats: [ALSPluginFormat] = [],
        projects: [PluginProjectReference] = [],
        instanceCount: Int = 0,
        lastUsed: Date? = nil,
        installedVersions: [String] = [],
        bundlePaths: [String] = [],
        note: String? = nil,
        wasPlaceholderInSomeSet: Bool = false,
        usesMainTrack: Bool = false
    ) {
        self.id = id
        self.name = name
        self.maker = maker
        self.kind = kind
        self.status = status
        self.matchKind = matchKind
        self.usedFormats = usedFormats
        self.installedFormats = installedFormats
        self.projects = projects
        self.instanceCount = instanceCount
        self.lastUsed = lastUsed
        self.installedVersions = installedVersions
        self.bundlePaths = bundlePaths
        self.note = note
        self.wasPlaceholderInSomeSet = wasPlaceholderInSomeSet
        self.usesMainTrack = usesMainTrack
    }

    public var isUsed: Bool { !projects.isEmpty }
    public var projectCount: Int { projects.count }
    public var projectNames: [String] { projects.map(\.name) }

    /// Distinct tracks across every project, in first-seen order.
    public var trackNames: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for project in projects {
            for track in project.trackNames where seen.insert(track).inserted {
                result.append(track)
            }
        }
        return result
    }

    /// Counted per project, so the same track name in two projects counts twice.
    public var trackCount: Int { projects.reduce(0) { $0 + $1.trackNames.count } }

    public var formatsDisplay: String { PluginFormatLabel.list(installedFormats) }
    public var usedFormatsDisplay: String { PluginFormatLabel.list(usedFormats) }

    /// "XLN Audio · AU" for the "Missing on this Mac" card header.
    public var makerFormatDisplay: String {
        let formats = usedFormats.isEmpty ? installedFormats : usedFormats
        let formatText = PluginFormatLabel.list(formats)
        guard let maker, !maker.isEmpty else { return formatText }
        return "\(maker) · \(formatText)"
    }

    /// "Used on 3 tracks in 2 projects:" — nil unless the row needs attention.
    public var attentionSummaryLine: String? {
        guard isUsed, status.isWarning else { return nil }
        let projectWord = projectCount == 1 ? "project" : "projects"
        let tracks = trackCount

        guard tracks > 0 else { return "Used in \(projectCount) \(projectWord):" }

        let onlyMainTrack = projects.allSatisfy { project in
            !project.trackNames.isEmpty
                && project.trackNames.allSatisfy { $0 == PluginTrackLabel.mainTrack }
        }
        if onlyMainTrack {
            return "Used on the master of \(projectCount) \(projectWord)."
        }
        let trackWord = tracks == 1 ? "track" : "tracks"
        return "Used on \(tracks) \(trackWord) in \(projectCount) \(projectWord):"
    }
}

/// An installed product that appears in no project. Grouped by product so the AU and
/// the VST3 of the same plugin are one chip.
public struct NeverUsedPluginProduct: Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var maker: String?
    public var formats: [ALSPluginFormat]
    public var bundlePaths: [String]

    public init(
        id: String,
        name: String,
        maker: String? = nil,
        formats: [ALSPluginFormat] = [],
        bundlePaths: [String] = []
    ) {
        self.id = id
        self.name = name
        self.maker = maker
        self.formats = formats
        self.bundlePaths = bundlePaths
    }

    public var formatsDisplay: String { PluginFormatLabel.list(formats) }
    /// For "Show in Finder".
    public var bundlePath: String? { bundlePaths.first }
}

public struct PluginFormatCount: Sendable, Equatable, Identifiable {
    public var format: ALSPluginFormat
    public var count: Int

    public init(format: ALSPluginFormat, count: Int) {
        self.format = format
        self.count = count
    }

    public var id: String { format.rawValue }
    public var display: String { "\(PluginFormatLabel.short(format)) \(count)" }
}

/// The filter chips above the table.
public enum PluginRowFilter: String, Sendable, Equatable, CaseIterable {
    case all
    case instruments
    case effects
    case missing
    case neverUsed

    public var displayName: String {
        switch self {
        case .all: "All"
        case .instruments: "Instruments"
        case .effects: "Effects"
        case .missing: "Missing"
        case .neverUsed: "Never used"
        }
    }
}

/// Everything the Plugins screen (DESIGN.md §3.4) renders, already aggregated.
public struct PluginLibrarySummary: Sendable, Equatable {
    /// Used products first (most used first), then installed-but-never-used ones.
    public var rows: [PluginRow]
    public var neverUsed: [NeverUsedPluginProduct]

    /// Distinct installed *products*. Smaller than the sum of `installedByFormat`,
    /// which counts bundles: one product usually ships as both an AU and a VST3.
    public var installedProductCount: Int
    public var installedByFormat: [PluginFormatCount]
    public var usedProductCount: Int
    public var projectsUsingPluginsCount: Int
    public var totalProjectCount: Int
    public var missingCount: Int
    public var olderVersionCount: Int
    public var unknownCount: Int
    public var neverUsedCount: Int

    public init(
        rows: [PluginRow] = [],
        neverUsed: [NeverUsedPluginProduct] = [],
        installedProductCount: Int = 0,
        installedByFormat: [PluginFormatCount] = [],
        usedProductCount: Int = 0,
        projectsUsingPluginsCount: Int = 0,
        totalProjectCount: Int = 0,
        missingCount: Int = 0,
        olderVersionCount: Int = 0,
        unknownCount: Int = 0,
        neverUsedCount: Int = 0
    ) {
        self.rows = rows
        self.neverUsed = neverUsed
        self.installedProductCount = installedProductCount
        self.installedByFormat = installedByFormat
        self.usedProductCount = usedProductCount
        self.projectsUsingPluginsCount = projectsUsingPluginsCount
        self.totalProjectCount = totalProjectCount
        self.missingCount = missingCount
        self.olderVersionCount = olderVersionCount
        self.unknownCount = unknownCount
        self.neverUsedCount = neverUsedCount
    }

    /// "VST3 41 · AU 52 · VST2 18"
    public var installedSubtitle: String {
        installedByFormat.filter { $0.count > 0 }.map(\.display).joined(separator: " · ")
    }

    /// "across 148 projects"
    public var usedSubtitle: String {
        let word = projectsUsingPluginsCount == 1 ? "project" : "projects"
        return "across \(projectsUsingPluginsCount) \(word)"
    }

    public var usedRows: [PluginRow] { rows.filter(\.isUsed) }

    /// The "Missing on this Mac" rail: missing plugins and older versions.
    public var needsAttentionRows: [PluginRow] { usedRows.filter { $0.status.isWarning } }

    public func rows(matching filter: PluginRowFilter) -> [PluginRow] {
        switch filter {
        case .all: usedRows
        case .instruments: usedRows.filter { $0.kind == .instrument }
        case .effects: usedRows.filter { $0.kind == .effect }
        case .missing: needsAttentionRows
        case .neverUsed: rows.filter { !$0.isUsed }
        }
    }

    /// Chips for "Installed but never used", with the "+21 more" count.
    public func neverUsedChips(limit: Int = 5) -> (names: [String], overflowCount: Int) {
        guard limit > 0, neverUsed.count > limit else {
            return (neverUsed.map(\.name), 0)
        }
        return (neverUsed.prefix(limit).map(\.name), neverUsed.count - limit)
    }
}
