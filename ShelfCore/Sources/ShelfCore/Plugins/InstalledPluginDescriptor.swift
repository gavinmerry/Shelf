import Foundation

/// The three Audio Unit four-char codes, spelled exactly as the `.als` records them.
///
/// All three are required: an entry missing one of them cannot be matched reliably,
/// and a partial match is the kind of guess this file exists to avoid.
public struct PluginAudioUnitCodes: Sendable, Hashable, Codable, CustomStringConvertible {
    public let type: String
    public let subType: String
    public let manufacturer: String

    public init?(type: String?, subType: String?, manufacturer: String?) {
        guard let type, let subType, let manufacturer,
              type.count == 4, subType.count == 4, manufacturer.count == 4
        else { return nil }
        self.type = type
        self.subType = subType
        self.manufacturer = manufacturer
    }

    /// Apple's own units. Installed, but noise in "installed but never used".
    public var isApple: Bool { manufacturer == "appl" }

    public var description: String { "\(type):\(subType):\(manufacturer)" }
}

/// One plugin installed on this Mac, as ShelfCore sees it.
///
/// **This is the type the app has to adapt to.** ShelfCore is portable and must not
/// import ShelfPlatform, so the app converts each `ShelfPlatform.InstalledPlugin`
/// into one of these: `format` maps case for case, `codes.typeCode` /
/// `.subTypeCode` / `.manufacturerCode` fill the three component codes, and
/// `classIDs` passes straight through.
public struct InstalledPluginDescriptor: Sendable, Hashable, Identifiable {
    public var format: ALSPluginFormat
    public var name: String
    /// Often absent: plenty of VST3 bundles carry no vendor key at all.
    public var vendor: String?
    /// Inconsistent across vendors ("3.2.7", "7.0.0.6447"). Never compared.
    public var version: String?
    public var bundlePath: String?
    /// Audio Units only.
    public var componentType: String?
    public var componentSubType: String?
    public var componentManufacturer: String?
    /// VST3 only: class IDs from `moduleinfo.json`, usually empty.
    public var classIDs: [String]

    public init(
        format: ALSPluginFormat,
        name: String,
        vendor: String? = nil,
        version: String? = nil,
        bundlePath: String? = nil,
        componentType: String? = nil,
        componentSubType: String? = nil,
        componentManufacturer: String? = nil,
        classIDs: [String] = []
    ) {
        self.format = format
        self.name = name
        self.vendor = vendor
        self.version = version
        self.bundlePath = bundlePath
        self.componentType = componentType
        self.componentSubType = componentSubType
        self.componentManufacturer = componentManufacturer
        self.classIDs = classIDs
    }

    public var id: String {
        let identifier = audioUnitCodes?.description
            ?? normalizedClassIDs.first
            ?? bundlePath
            ?? PluginNameKey.exact(name)
        return "\(format.rawValue)|\(identifier)|\(PluginNameKey.exact(name))"
    }

    public var audioUnitCodes: PluginAudioUnitCodes? {
        guard format == .audioUnit else { return nil }
        return PluginAudioUnitCodes(
            type: componentType,
            subType: componentSubType,
            manufacturer: componentManufacturer
        )
    }

    public var isAppleAudioUnit: Bool { audioUnitCodes?.isApple ?? false }

    public var normalizedClassIDs: [String] {
        classIDs.compactMap(PluginClassID.normalize)
    }

    public var kind: PluginKind {
        PluginKind.fromAudioUnitType(componentType)
    }

    /// Grouping key for the screen: one product, however many bundles it ships.
    public var productKey: String {
        let key = PluginNameKey.exact(name)
        return key.isEmpty ? id : key
    }
}

public enum PluginClassID {
    /// VST3 class IDs arrive as 32 hex characters, sometimes braced or hyphenated.
    /// Returns nil for anything that is not 32 hex characters once cleaned up.
    public static func normalize(_ raw: String) -> String? {
        var cleaned = ""
        cleaned.reserveCapacity(32)
        for character in raw.uppercased() where character.isHexDigit {
            cleaned.append(character)
        }
        guard cleaned.count == 32 else { return nil }
        return cleaned
    }
}

/// Lookup tables over the installed set. Built once per scan and reused for every
/// plugin of every set.
public struct InstalledPluginIndex: Sendable {
    public let plugins: [InstalledPluginDescriptor]

    private let byCodes: [PluginAudioUnitCodes: [Int]]
    private let byClassID: [String: [Int]]
    private let byName: [String: [Int]]
    private let byFamily: [String: [Int]]

    public init(_ plugins: [InstalledPluginDescriptor]) {
        var unique: [InstalledPluginDescriptor] = []
        var seen = Set<InstalledPluginDescriptor>()
        for plugin in plugins where seen.insert(plugin).inserted {
            unique.append(plugin)
        }

        var byCodes: [PluginAudioUnitCodes: [Int]] = [:]
        var byClassID: [String: [Int]] = [:]
        var byName: [String: [Int]] = [:]
        var byFamily: [String: [Int]] = [:]

        for (offset, plugin) in unique.enumerated() {
            if let codes = plugin.audioUnitCodes {
                byCodes[codes, default: []].append(offset)
            }
            for classID in plugin.normalizedClassIDs {
                byClassID[classID, default: []].append(offset)
            }
            let nameKey = PluginNameKey.exact(plugin.name)
            if !nameKey.isEmpty {
                byName[nameKey, default: []].append(offset)
            }
            if let alias = PluginNameKey.withoutVendorPrefix(plugin.name, vendor: plugin.vendor),
               alias != nameKey {
                byName[alias, default: []].append(offset)
            }
            if let stem = PluginNameKey.familyStem(plugin.name) {
                byFamily[stem, default: []].append(offset)
            }
        }

        self.plugins = unique
        self.byCodes = byCodes
        self.byClassID = byClassID
        self.byName = byName
        self.byFamily = byFamily
    }

    public var isEmpty: Bool { plugins.isEmpty }

    public func descriptors(forCodes codes: PluginAudioUnitCodes) -> [InstalledPluginDescriptor] {
        (byCodes[codes] ?? []).map { plugins[$0] }
    }

    public func descriptors(forClassID classID: String) -> [InstalledPluginDescriptor] {
        guard let normalized = PluginClassID.normalize(classID) else { return [] }
        return (byClassID[normalized] ?? []).map { plugins[$0] }
    }

    public func descriptors(named name: String) -> [InstalledPluginDescriptor] {
        let key = PluginNameKey.exact(name)
        guard !key.isEmpty else { return [] }
        return (byName[key] ?? []).map { plugins[$0] }
    }

    public func descriptors(inFamily stem: String) -> [InstalledPluginDescriptor] {
        (byFamily[stem] ?? []).map { plugins[$0] }
    }
}
