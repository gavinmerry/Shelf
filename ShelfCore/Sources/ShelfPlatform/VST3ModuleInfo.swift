import Foundation

/// The subset of `Contents/Resources/moduleinfo.json` Shelf uses.
///
/// Rare (a small minority of bundles ship one) so it is a bonus on top of name
/// matching, never the basis for it.
public struct VST3ModuleInfo: Sendable, Hashable, Decodable {
    public let name: String?
    public let version: String?
    public let vendor: String?
    public let classes: [VST3ModuleClass]

    public init(name: String?, version: String?, vendor: String?, classes: [VST3ModuleClass]) {
        self.name = name
        self.version = version
        self.vendor = vendor
        self.classes = classes
    }

    private enum CodingKeys: String, CodingKey {
        case name = "Name"
        case version = "Version"
        case factoryInfo = "Factory Info"
        case classes = "Classes"
    }

    private struct FactoryInfo: Decodable {
        let vendor: String?
        private enum CodingKeys: String, CodingKey { case vendor = "Vendor" }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        vendor = try container.decodeIfPresent(FactoryInfo.self, forKey: .factoryInfo)?.vendor
        classes = try container.decodeIfPresent([VST3ModuleClass].self, forKey: .classes) ?? []
    }

    /// Class IDs of the audio-processing classes, uppercased. These are what a
    /// `.als` `Vst3PluginInfo/Uid` resolves to.
    public var audioClassIDs: [String] {
        classes
            .filter { $0.category == "Audio Module Class" }
            .map { $0.cid.uppercased() }
    }
}

public struct VST3ModuleClass: Sendable, Hashable, Decodable {
    public let cid: String
    public let name: String?
    public let category: String?
    public let vendor: String?
    public let version: String?
    public let subCategories: [String]

    public init(
        cid: String,
        name: String?,
        category: String?,
        vendor: String?,
        version: String?,
        subCategories: [String]
    ) {
        self.cid = cid
        self.name = name
        self.category = category
        self.vendor = vendor
        self.version = version
        self.subCategories = subCategories
    }

    private enum CodingKeys: String, CodingKey {
        case cid = "CID"
        case name = "Name"
        case category = "Category"
        case vendor = "Vendor"
        case version = "Version"
        case subCategories = "Sub Categories"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cid = try container.decode(String.self, forKey: .cid)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        category = try container.decodeIfPresent(String.self, forKey: .category)
        vendor = try container.decodeIfPresent(String.self, forKey: .vendor)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        subCategories = try container.decodeIfPresent([String].self, forKey: .subCategories) ?? []
    }
}

public enum VST3ModuleInfoReader {
    /// Returns `nil` when the bundle has no `moduleinfo.json` or it cannot be parsed
    /// even after sanitising. A missing or broken file is never fatal.
    public static func read(bundleAt bundleURL: URL) -> VST3ModuleInfo? {
        let url = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("moduleinfo.json", isDirectory: false)
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        return try? TolerantJSON.decode(VST3ModuleInfo.self, from: data)
    }
}
