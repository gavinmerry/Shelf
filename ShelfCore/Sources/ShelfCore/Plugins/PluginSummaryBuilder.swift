import Foundation

public struct PluginSummaryOptions: Sendable, Equatable {
    /// Apple's own Audio Units are installed, but there are hundreds of them and
    /// listing them as "never used" buries the user's own plugins. They always take
    /// part in matching; this only affects the installed and never-used figures.
    public var includeAppleAudioUnits: Bool

    public init(includeAppleAudioUnits: Bool = false) {
        self.includeAppleAudioUnits = includeAppleAudioUnits
    }

    public static let `default` = PluginSummaryOptions()
}

/// Turns per-project plugin use plus the installed-plugin list into the Plugins
/// screen's model. Everything the screen shows is computed here, once.
public enum PluginSummaryBuilder {
    public static func build(
        usage: [PluginProjectUsage],
        installed: [InstalledPluginDescriptor],
        options: PluginSummaryOptions = .default
    ) -> PluginLibrarySummary {
        build(usage: usage, index: InstalledPluginIndex(installed), options: options)
    }

    public static func build(
        usage: [PluginProjectUsage],
        index: InstalledPluginIndex,
        options: PluginSummaryOptions = .default
    ) -> PluginLibrarySummary {
        let matcher = PluginMatcher(index: index)

        var matchCache: [String: PluginMatch] = [:]
        var order: [String] = []
        var groups: [String: Accumulator] = [:]
        var matchedDescriptorIDs = Set<String>()
        var projectsUsingPlugins = Set<String>()

        for project in usage {
            let plugins = project.plugins
            guard !plugins.isEmpty else { continue }
            projectsUsingPlugins.insert(project.projectID)

            for plugin in plugins {
                let identity = plugin.identity
                let cacheKey = "\(identity.format.rawValue)|\(identity.deduplicationKey)"
                let match: PluginMatch
                if let cached = matchCache[cacheKey] {
                    match = cached
                } else {
                    match = matcher.match(identity)
                    matchCache[cacheKey] = match
                }
                matchedDescriptorIDs.formUnion(match.installed.map(\.id))

                let key = groupKey(for: identity)
                if groups[key] == nil {
                    order.append(key)
                    groups[key] = Accumulator(id: key, name: identity.name)
                }
                groups[key]?.add(plugin: plugin, match: match, project: project)
            }
        }

        var usedRows = order.compactMap { groups[$0]?.makeRow() }
        usedRows.sort(by: Self.rowOrder)

        let visibleInstalled = index.plugins.filter {
            options.includeAppleAudioUnits || !$0.isAppleAudioUnit
        }
        let neverUsedDescriptors = visibleInstalled.filter { !matchedDescriptorIDs.contains($0.id) }
        let neverUsedGroups = groupNeverUsed(neverUsedDescriptors)

        let summaryRows = usedRows + neverUsedGroups.map(\.row)

        var installedProducts = Set<String>()
        var formatCounts: [ALSPluginFormat: Int] = [:]
        for descriptor in visibleInstalled {
            installedProducts.insert(descriptor.productKey)
            formatCounts[descriptor.format, default: 0] += 1
        }

        return PluginLibrarySummary(
            rows: summaryRows,
            neverUsed: neverUsedGroups.map(\.product),
            installedProductCount: installedProducts.count,
            installedByFormat: PluginFormatLabel.displayOrder.map {
                PluginFormatCount(format: $0, count: formatCounts[$0] ?? 0)
            },
            usedProductCount: usedRows.count,
            projectsUsingPluginsCount: projectsUsingPlugins.count,
            totalProjectCount: usage.count,
            missingCount: usedRows.filter { $0.status == .missing }.count,
            olderVersionCount: usedRows.filter { $0.status == .olderVersion }.count,
            unknownCount: usedRows.filter { $0.status == .unknown }.count,
            neverUsedCount: neverUsedGroups.count
        )
    }

    /// Products are grouped by normalised name so one plugin used as both an AU and a
    /// VST3 is one row. A device with no readable name falls back to its own identity
    /// so unnamed devices never collapse into each other.
    static func groupKey(for identity: ALSPluginIdentity) -> String {
        let key = PluginNameKey.exact(identity.name)
        guard !key.isEmpty else {
            return "identity:\(identity.format.rawValue)|\(identity.deduplicationKey)"
        }
        return "name:\(key)"
    }

    /// Most used first, as the mockup's "Sorted by most used" label promises, with
    /// name and id as tie-breakers so the order is stable.
    static func rowOrder(_ lhs: PluginRow, _ rhs: PluginRow) -> Bool {
        if lhs.projectCount != rhs.projectCount { return lhs.projectCount > rhs.projectCount }
        if lhs.instanceCount != rhs.instanceCount { return lhs.instanceCount > rhs.instanceCount }
        let left = lhs.name.lowercased()
        let right = rhs.name.lowercased()
        if left != right { return left < right }
        return lhs.id < rhs.id
    }

    private static func groupNeverUsed(
        _ descriptors: [InstalledPluginDescriptor]
    ) -> [(product: NeverUsedPluginProduct, row: PluginRow)] {
        var order: [String] = []
        var groups: [String: [InstalledPluginDescriptor]] = [:]
        for descriptor in descriptors {
            let key = descriptor.productKey
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(descriptor)
        }

        return order.compactMap { key in
            guard let members = groups[key], let first = members.first else { return nil }
            let formats = PluginFormatLabel.sorted(members.map(\.format))
            let paths = members.compactMap(\.bundlePath)
            let maker = members.compactMap(\.vendor).first { !$0.isEmpty }
            let product = NeverUsedPluginProduct(
                id: key,
                name: first.name,
                maker: maker,
                formats: formats,
                bundlePaths: paths
            )
            let row = PluginRow(
                id: "never-used:\(key)",
                name: first.name,
                maker: maker,
                kind: PluginKind.resolve(members.map(\.kind)),
                status: .installed,
                matchKind: .none,
                installedFormats: formats,
                installedVersions: Self.uniqueVersions(members),
                bundlePaths: paths
            )
            return (product, row)
        }
    }

    private static func uniqueVersions(_ descriptors: [InstalledPluginDescriptor]) -> [String] {
        var seen = Set<String>()
        return descriptors.compactMap(\.version).filter { seen.insert($0).inserted }
    }
}

/// Gathers every use of one product across every project before a row is made.
private struct Accumulator {
    let id: String
    var name: String
    var maker: String?
    var kinds: [PluginKind] = []
    var statuses: [PluginStatus] = []
    var matchKinds: [PluginMatchKind] = []
    var usedFormats: [ALSPluginFormat] = []
    var installed: [InstalledPluginDescriptor] = []
    var notes: [(status: PluginStatus, text: String)] = []
    var wasPlaceholder = false
    var usesMainTrack = false
    var instanceCount = 0
    var lastUsed: Date?
    var projectOrder: [String] = []
    var projects: [String: PluginProjectReference] = [:]

    init(id: String, name: String) {
        self.id = id
        self.name = name
    }

    mutating func add(plugin: ALSPlugin, match: PluginMatch, project: PluginProjectUsage) {
        if name.isEmpty { name = plugin.identity.name }
        if maker == nil || maker?.isEmpty == true {
            maker = [plugin.identity.manufacturer, match.installed.compactMap(\.vendor).first]
                .compactMap { $0 }
                .first { !$0.isEmpty }
        }

        kinds.append(match.kind)
        statuses.append(match.status)
        matchKinds.append(match.matchKind)
        if !usedFormats.contains(plugin.identity.format) {
            usedFormats.append(plugin.identity.format)
        }
        for descriptor in match.installed where !installed.contains(descriptor) {
            installed.append(descriptor)
        }
        for descriptor in match.familyAlternatives where !installed.contains(descriptor) {
            // Listed so the UI can name the version that *is* installed. It does not
            // make the row installed: `statuses` decides that.
            installed.append(descriptor)
        }
        if let note = match.note { notes.append((match.status, note)) }
        if match.wasPlaceholderInSet { wasPlaceholder = true }
        if plugin.instances.contains(where: { $0.location == .mainTrack }) { usesMainTrack = true }

        instanceCount += plugin.instances.count
        if let modified = project.lastModified {
            lastUsed = max(lastUsed ?? modified, modified)
        }

        let tracks = PluginTrackLabel.labels(for: plugin.instances)
        if var existing = projects[project.projectID] {
            existing.instanceCount += plugin.instances.count
            for track in tracks where !existing.trackNames.contains(track) {
                existing.trackNames.append(track)
            }
            projects[project.projectID] = existing
        } else {
            projectOrder.append(project.projectID)
            projects[project.projectID] = PluginProjectReference(
                id: project.projectID,
                name: project.projectName,
                trackNames: tracks,
                instanceCount: plugin.instances.count,
                lastModified: project.lastModified
            )
        }
    }

    func makeRow() -> PluginRow {
        let status = PluginStatus.resolve(statuses)
        let installedFormats: [ALSPluginFormat]
        let versions: [String]
        if status == .installed {
            installedFormats = PluginFormatLabel.sorted(installed.map(\.format))
            var seen = Set<String>()
            versions = installed.compactMap(\.version).filter { seen.insert($0).inserted }
        } else {
            // Nothing matched well enough to claim a format is installed, so the
            // Formats column stays "—" even when a family alternative exists.
            installedFormats = []
            versions = []
        }

        return PluginRow(
            id: id,
            name: name,
            maker: maker,
            kind: PluginKind.resolve(kinds),
            status: status,
            matchKind: matchKinds.first { $0 != .none } ?? .none,
            usedFormats: PluginFormatLabel.sorted(usedFormats),
            installedFormats: installedFormats,
            projects: projectOrder.compactMap { projects[$0] },
            instanceCount: instanceCount,
            lastUsed: lastUsed,
            installedVersions: versions,
            bundlePaths: installed.compactMap(\.bundlePath),
            note: notes.first { $0.status == status }?.text ?? notes.first?.text,
            wasPlaceholderInSomeSet: wasPlaceholder,
            usesMainTrack: usesMainTrack
        )
    }
}
