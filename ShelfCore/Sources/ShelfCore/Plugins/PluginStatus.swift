import Foundation

/// What Shelf can honestly say about a plugin a set uses.
///
/// `.unknown` exists because the alternative is a false positive: a device with no
/// name and no identifier cannot be called missing. DESIGN.md §3.4 names only the
/// first three, so the UI shows no pill for `.unknown`.
public enum PluginStatus: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case installed
    case missing
    case olderVersion
    case unknown

    public var displayName: String {
        switch self {
        case .installed: "Installed"
        case .missing: "Missing"
        case .olderVersion: "Older version"
        case .unknown: "Not sure"
        }
    }

    /// Only these two belong in "Missing on this Mac" and the health cards.
    public var isWarning: Bool { self == .missing || self == .olderVersion }

    /// The group status when one product was used in several formats. Any evidence
    /// that the product is on the Mac outranks every weaker verdict.
    public static func resolve(_ statuses: some Sequence<PluginStatus>) -> PluginStatus {
        var sawOlder = false
        var sawMissing = false
        for status in statuses {
            switch status {
            case .installed: return .installed
            case .olderVersion: sawOlder = true
            case .missing: sawMissing = true
            case .unknown: break
            }
        }
        if sawOlder { return .olderVersion }
        if sawMissing { return .missing }
        return .unknown
    }
}

/// How a used plugin was tied to something on disk. Exposed so the UI can be as
/// precise as the evidence allows.
public enum PluginMatchKind: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    /// All three Audio Unit four-char codes agreed. The only fully reliable route.
    case audioUnitCodes
    /// The VST3 class ID agreed. Only possible when the bundle shipped a
    /// `moduleinfo.json`, which roughly 10 of 224 installed bundles do.
    case vst3ClassID
    /// Normalised names agreed, in the same format.
    case name
    /// Normalised names agreed, but only in a different format. The product is on
    /// the Mac; the exact format the set asks for may not be.
    case nameOtherFormat
    /// Only the product family agreed, under a different version number. Never
    /// treated as installed.
    case productFamily
    case none

    public var isExactIdentifier: Bool { self == .audioUnitCodes || self == .vst3ClassID }

    public var provesInstalled: Bool {
        switch self {
        case .audioUnitCodes, .vst3ClassID, .name, .nameOtherFormat: true
        case .productFamily, .none: false
        }
    }
}

/// Enough to drive the Instruments / Effects filter chips. The specific category the
/// mockup shows under a name ("EQ", "Reverb") is nowhere in the data, so it is absent.
public enum PluginKind: String, Sendable, Equatable, Hashable, CaseIterable, Codable {
    case instrument
    case effect
    case unknown

    public var displayName: String? {
        switch self {
        case .instrument: "Instrument"
        case .effect: "Effect"
        case .unknown: nil
        }
    }

    /// VST3 `DeviceType`: 1 = instrument, 2 = audio effect.
    public static func fromVST3DeviceType(_ deviceType: Int?) -> PluginKind {
        switch deviceType {
        case 1: .instrument
        case 2: .effect
        default: .unknown
        }
    }

    /// The Audio Unit `ComponentType` four-char code.
    public static func fromAudioUnitType(_ type: String?) -> PluginKind {
        switch type {
        case "aumu", "augn": .instrument
        case "aufx", "aumf": .effect
        default: .unknown
        }
    }

    public static func resolve(_ kinds: some Sequence<PluginKind>) -> PluginKind {
        for kind in kinds where kind != .unknown { return kind }
        return .unknown
    }
}

/// Format spelling and ordering for the Plugins screen. Kept as its own type rather
/// than an extension on `ALSPluginFormat` so nothing here collides with the parser.
public enum PluginFormatLabel {
    /// VST3 first, then AU, then VST2 — the order the stat card uses.
    public static let displayOrder: [ALSPluginFormat] = [.vst3, .audioUnit, .vst2]

    /// Shown when a row has no installed counterpart at all.
    public static let none = "—"

    public static func short(_ format: ALSPluginFormat) -> String {
        switch format {
        case .vst3: "VST3"
        case .audioUnit: "AU"
        case .vst2: "VST2"
        }
    }

    public static func sorted(_ formats: some Sequence<ALSPluginFormat>) -> [ALSPluginFormat] {
        let present = Set(formats)
        return displayOrder.filter(present.contains)
    }

    /// "VST3 · AU", or "—" when the sequence is empty.
    public static func list(_ formats: some Sequence<ALSPluginFormat>) -> String {
        let names = sorted(formats).map(short)
        return names.isEmpty ? none : names.joined(separator: " · ")
    }
}
