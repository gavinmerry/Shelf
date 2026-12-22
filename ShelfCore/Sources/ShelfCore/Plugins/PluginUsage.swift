import Foundation

/// The plugins one project uses, as the Plugins screen needs them.
///
/// The caller decides what "the project's plugins" means — the current set only, or
/// the union across every version — and passes the already-parsed `ALSPlugin` list.
public struct PluginProjectUsage: Sendable, Equatable {
    public var projectID: String
    public var projectName: String
    /// Feeds the "last used" column. Normally the project's last-modified date.
    public var lastModified: Date?
    public var plugins: [ALSPlugin]

    public init(
        projectID: String,
        projectName: String,
        lastModified: Date? = nil,
        plugins: [ALSPlugin]
    ) {
        self.projectID = projectID
        self.projectName = projectName
        self.lastModified = lastModified
        self.plugins = plugins
    }

    public init(
        projectID: String,
        projectName: String,
        lastModified: Date? = nil,
        document: ALSDocument
    ) {
        self.init(
            projectID: projectID,
            projectName: projectName,
            lastModified: lastModified,
            plugins: document.plugins
        )
    }

    /// Builds the plugin list from a raw device list, filtering built-ins out here
    /// rather than trusting that the caller already did.
    public init(
        projectID: String,
        projectName: String,
        lastModified: Date? = nil,
        devices: [ALSDevice]
    ) {
        self.init(
            projectID: projectID,
            projectName: projectName,
            lastModified: lastModified,
            plugins: Self.plugins(from: devices)
        )
    }

    /// A device is a third-party plugin if and only if it carries a `PluginDesc`
    /// child (DESIGN.md §4.7), which is what `ALSDevice.isPlugin` reports. Reverb,
    /// Delay, Limiter, DrumGroupDevice and DrumCell have none, so they can never
    /// reach the Plugins screen. Devices with no parsed identity are dropped too: a
    /// `PluginDesc` Shelf could not read is not evidence of anything.
    public static func plugins(from devices: [ALSDevice]) -> [ALSPlugin] {
        var order: [String] = []
        var byKey: [String: ALSPlugin] = [:]

        for device in devices {
            guard device.isPlugin, let identity = device.plugin else { continue }
            let key = identity.deduplicationKey
            let instance = ALSPluginInstance(location: device.location, trackName: device.trackName)
            if byKey[key] != nil {
                byKey[key]?.instances.append(instance)
            } else {
                order.append(key)
                byKey[key] = ALSPlugin(identity: identity, instances: [instance])
            }
        }

        return order.compactMap { byKey[$0] }
    }

    public var usesPlugins: Bool { !plugins.isEmpty }
}

public enum PluginTrackLabel {
    /// The mockup's wording for `LiveSet/MainTrack`, which holds devices but is not
    /// one of the `Tracks`.
    public static let mainTrack = "Master"
    public static let preHearTrack = "Preview"

    public static func label(for instance: ALSPluginInstance) -> String? {
        if let name = instance.trackName {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        switch instance.location {
        case .mainTrack: return mainTrack
        case .preHearTrack: return preHearTrack
        case .track, .unknown: return nil
        }
    }

    public static func labels(for instances: [ALSPluginInstance]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for instance in instances {
            guard let label = label(for: instance), seen.insert(label).inserted else { continue }
            result.append(label)
        }
        return result
    }
}
