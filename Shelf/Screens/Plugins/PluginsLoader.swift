import Foundation
import Observation
import ShelfCore
import ShelfPlatform

/// Loads everything the Plugins screen shows (DESIGN.md §3.4).
///
/// Two inputs meet here: the plugin rows the indexer already wrote for every set, and a live
/// scan of this Mac's plugin folders. `PluginSummaryBuilder` does all the aggregation, so the
/// screen renders a value it never has to re-derive.
@MainActor
@Observable
final class PluginsLoader {
    private(set) var summary: PluginLibrarySummary?
    private(set) var isLoading = false
    /// When the plugin folders were last read. Nil until the first scan finishes.
    private(set) var lastCheckedAt: Date?
    private(set) var failure: String?
    /// Bundles and registry entries the scan saw, before Apple's own units are dropped.
    private(set) var scannedPluginCount = 0

    /// Kept so a library change can rebuild the summary without walking several hundred
    /// bundles again. Cleared by `recheck()`.
    private var installed: [InstalledPluginDescriptor]?
    private var loadID = 0

    func refresh(database: ShelfDatabase, projects: [LibraryStore.ProjectSummary]) async {
        loadID += 1
        let id = loadID
        isLoading = true
        defer { if id == loadID { isLoading = false } }

        let descriptors: [InstalledPluginDescriptor]
        if let installed {
            descriptors = installed
        } else {
            descriptors = await Self.scanInstalled()
            guard id == loadID else { return }
            installed = descriptors
            lastCheckedAt = Date()
            scannedPluginCount = descriptors.count
        }

        let usage = await Self.usage(database: database, projects: projects)
        guard id == loadID else { return }

        let built = await Task.detached(priority: .userInitiated) {
            PluginSummaryBuilder.build(usage: usage, installed: descriptors)
        }.value
        guard id == loadID else { return }
        summary = built
        failure = nil
    }

    /// The "Re-check plugin folders" button: throw the cached scan away and read the folders again.
    func recheck(database: ShelfDatabase, projects: [LibraryStore.ProjectSummary]) async {
        installed = nil
        await refresh(database: database, projects: projects)
    }

    // MARK: - Installed

    private static func scanInstalled() async -> [InstalledPluginDescriptor] {
        let result = await InstalledPluginScanner().scan()
        return result.plugins.map(descriptor)
    }

    /// ShelfCore cannot import ShelfPlatform, so the app is the only place these two
    /// representations of "a plugin on this Mac" can meet.
    static func descriptor(_ plugin: InstalledPlugin) -> InstalledPluginDescriptor {
        InstalledPluginDescriptor(
            format: format(plugin.format),
            name: plugin.name,
            vendor: plugin.vendor,
            version: plugin.version,
            bundlePath: plugin.bundlePath,
            componentType: plugin.codes?.typeCode,
            componentSubType: plugin.codes?.subTypeCode,
            componentManufacturer: plugin.codes?.manufacturerCode,
            classIDs: plugin.classIDs)
    }

    private static func format(_ format: InstalledPluginFormat) -> ALSPluginFormat {
        switch format {
        case .audioUnit: .audioUnit
        case .vst3: .vst3
        case .vst2: .vst2
        }
    }

    // MARK: - Usage

    /// One read per project rather than one join: `LibraryStore` exposes plugin use per set.
    /// Projects with no current set are still listed so the project totals stay honest.
    private static func usage(
        database: ShelfDatabase,
        projects: [LibraryStore.ProjectSummary]
    ) async -> [PluginProjectUsage] {
        let library = database.library
        var result: [PluginProjectUsage] = []
        result.reserveCapacity(projects.count)

        for summary in projects {
            guard let projectID = summary.project.id else { continue }
            var plugins: [ALSPlugin] = []
            if let setID = summary.currentSet?.id {
                let records = (try? await library.pluginUses(setID: setID)) ?? []
                plugins = records.map(plugin)
            }
            result.append(
                PluginProjectUsage(
                    projectID: String(projectID),
                    projectName: summary.project.displayName,
                    lastModified: summary.project.lastModified,
                    plugins: plugins))
        }
        return result
    }

    /// Rebuilds the parsed identity from what the indexer stored. Everything the matcher needs
    /// survives the round trip except the VST3 `DeviceType` and the placeholder flag, neither of
    /// which the schema keeps; both degrade to "unknown", never to a guess.
    static func plugin(_ record: PluginUseRecord) -> ALSPlugin {
        let format = alsFormat(record.format)
        let codes = format == .audioUnit ? audioUnitCodes(record.uidOrCodes) : nil

        let identity = ALSPluginIdentity(
            format: format,
            name: record.name,
            uid: record.uidOrCodes,
            manufacturer: record.maker,
            componentType: codes?.type,
            componentSubType: codes?.subType,
            componentManufacturer: codes?.manufacturer)

        // The track index is not stored, so every instance is located `.unknown`; the track
        // *name* is what the screen shows, and that did survive.
        var instances = record.trackNames.map {
            ALSPluginInstance(location: .unknown, trackName: $0)
        }
        let unnamed = max(record.count - instances.count, instances.isEmpty ? 1 : 0)
        instances.append(
            contentsOf: Array(
                repeating: ALSPluginInstance(location: .unknown, trackName: nil),
                count: unnamed))

        return ALSPlugin(identity: identity, instances: instances)
    }

    private static func alsFormat(_ format: PluginUseRecord.Format) -> ALSPluginFormat {
        switch format {
        case .vst3: .vst3
        case .audioUnit: .audioUnit
        case .vst2: .vst2
        }
    }

    /// `uid_or_codes` holds `type:subtype:manufacturer` for an Audio Unit. Read at fixed
    /// offsets, since a four-char code may itself contain a colon.
    static func audioUnitCodes(
        _ raw: String?
    ) -> (type: String, subType: String, manufacturer: String)? {
        guard let raw, raw.count == 14 else { return nil }
        let characters = Array(raw)
        guard characters[4] == ":", characters[9] == ":" else { return nil }
        return (
            String(characters[0..<4]),
            String(characters[5..<9]),
            String(characters[10..<14]))
    }
}
