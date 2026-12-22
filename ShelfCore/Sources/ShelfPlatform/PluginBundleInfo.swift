import Foundation

/// One entry of a `.component` bundle's `AudioComponents` array. This is the only
/// supported way to get a bundle path for an entry in the AudioComponent registry,
/// which exposes none.
public struct AudioComponentPlistEntry: Sendable, Hashable {
    public let type: UInt32
    public let subType: UInt32
    public let manufacturer: UInt32
    public let name: String?
    public let version: UInt32?

    public init(type: UInt32, subType: UInt32, manufacturer: UInt32, name: String?, version: UInt32?) {
        self.type = type
        self.subType = subType
        self.manufacturer = manufacturer
        self.name = name
        self.version = version
    }

    public var codes: AudioComponentCodes {
        AudioComponentCodes(type: type, subType: subType, manufacturer: manufacturer)
    }
}

/// The identity triple an Audio Unit is matched on, both in the registry and in a `.als`.
public struct AudioComponentCodes: Sendable, Hashable, Codable, CustomStringConvertible {
    public let type: UInt32
    public let subType: UInt32
    public let manufacturer: UInt32

    public init(type: UInt32, subType: UInt32, manufacturer: UInt32) {
        self.type = type
        self.subType = subType
        self.manufacturer = manufacturer
    }

    /// `.als` stores the three codes as signed `Int32`; `UInt32(value)` traps on the
    /// real negative values, so reinterpret the bit pattern.
    public init(signedType: Int32, signedSubType: Int32, signedManufacturer: Int32) {
        self.init(
            type: UInt32(bitPattern: signedType),
            subType: UInt32(bitPattern: signedSubType),
            manufacturer: UInt32(bitPattern: signedManufacturer)
        )
    }

    public var typeCode: String { OSTypeCode.string(type) }
    public var subTypeCode: String { OSTypeCode.string(subType) }
    public var manufacturerCode: String { OSTypeCode.string(manufacturer) }

    public var isApple: Bool { manufacturerCode == "appl" }

    public var description: String { "\(typeCode) \(subTypeCode) \(manufacturerCode)" }
}

public struct PluginBundleInfo: Sendable, Hashable {
    public let bundleURL: URL
    public let bundleName: String?
    public let displayName: String?
    public let shortVersion: String?
    public let bundleVersion: String?
    public let bundleIdentifier: String?
    public let copyright: String?
    public let audioComponents: [AudioComponentPlistEntry]

    public init(
        bundleURL: URL,
        bundleName: String?,
        displayName: String?,
        shortVersion: String?,
        bundleVersion: String?,
        bundleIdentifier: String?,
        copyright: String?,
        audioComponents: [AudioComponentPlistEntry]
    ) {
        self.bundleURL = bundleURL
        self.bundleName = bundleName
        self.displayName = displayName
        self.shortVersion = shortVersion
        self.bundleVersion = bundleVersion
        self.bundleIdentifier = bundleIdentifier
        self.copyright = copyright
        self.audioComponents = audioComponents
    }

    /// Falls back to the bundle's own file name, which is always present and is what
    /// the user sees in Finder.
    public var bestName: String {
        if let displayName, !displayName.isEmpty { return displayName }
        if let bundleName, !bundleName.isEmpty { return bundleName }
        return bundleURL.deletingPathExtension().lastPathComponent
    }

}

public enum PluginBundleInfoReader {
    /// Reads `Contents/Info.plist`. Returns `nil` rather than throwing for a bundle
    /// that is missing, unreadable or malformed, so one bad vendor cannot stop a scan.
    public static func read(bundleAt bundleURL: URL) -> PluginBundleInfo? {
        let plistURL = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist", isDirectory: false)
        guard let data = try? Data(contentsOf: plistURL, options: [.mappedIfSafe]) else { return nil }
        guard
            let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let plist = object as? [String: Any]
        else { return nil }

        return PluginBundleInfo(
            bundleURL: bundleURL,
            bundleName: plist["CFBundleName"] as? String,
            displayName: plist["CFBundleDisplayName"] as? String,
            shortVersion: string(plist["CFBundleShortVersionString"]),
            bundleVersion: string(plist["CFBundleVersion"]),
            bundleIdentifier: plist["CFBundleIdentifier"] as? String,
            copyright: plist["NSHumanReadableCopyright"] as? String,
            audioComponents: audioComponents(from: plist)
        )
    }

    private static func string(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private static func audioComponents(from plist: [String: Any]) -> [AudioComponentPlistEntry] {
        guard let raw = plist["AudioComponents"] as? [Any] else { return [] }
        return raw.compactMap { element in
            guard let dict = element as? [String: Any] else { return nil }
            guard
                let type = code(dict["type"]),
                let subType = code(dict["subtype"]),
                let manufacturer = code(dict["manufacturer"])
            else { return nil }
            return AudioComponentPlistEntry(
                type: type,
                subType: subType,
                manufacturer: manufacturer,
                name: dict["name"] as? String,
                version: (dict["version"] as? NSNumber).map { UInt32(bitPattern: $0.int32Value) }
            )
        }
    }

    /// `AudioComponents` codes appear either as four-character strings or as numbers.
    private static func code(_ value: Any?) -> UInt32? {
        if let s = value as? String { return OSTypeCode.value(s) }
        if let n = value as? NSNumber { return UInt32(bitPattern: n.int32Value) }
        return nil
    }
}
