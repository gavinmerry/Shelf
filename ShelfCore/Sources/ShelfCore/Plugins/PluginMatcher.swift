import Foundation

/// The verdict for one plugin identity a set uses.
public struct PluginMatch: Sendable, Equatable {
    public var identity: ALSPluginIdentity
    public var status: PluginStatus
    public var matchKind: PluginMatchKind
    /// Every installed bundle Shelf tied to this plugin, in index order. Empty when
    /// nothing matched.
    public var installed: [InstalledPluginDescriptor]
    /// Same product family, different version number. Only populated for
    /// `.olderVersion`, and never treated as proof that the plugin is installed.
    public var familyAlternatives: [InstalledPluginDescriptor]
    /// True when the installed family member's version number is higher than the
    /// one in the name the set recorded. Nil when either number is unreadable.
    public var installedIsNewer: Bool?
    /// Ready-to-render explanation for the "Missing on this Mac" card. Nil unless
    /// there is something specific to say.
    public var note: String?
    /// Live could not load this plugin when the set was saved
    /// (`IsPlaceholderDevice`). A hint about then, not about now.
    public var wasPlaceholderInSet: Bool
    public var kind: PluginKind

    public init(
        identity: ALSPluginIdentity,
        status: PluginStatus,
        matchKind: PluginMatchKind,
        installed: [InstalledPluginDescriptor] = [],
        familyAlternatives: [InstalledPluginDescriptor] = [],
        installedIsNewer: Bool? = nil,
        note: String? = nil,
        wasPlaceholderInSet: Bool = false,
        kind: PluginKind = .unknown
    ) {
        self.identity = identity
        self.status = status
        self.matchKind = matchKind
        self.installed = installed
        self.familyAlternatives = familyAlternatives
        self.installedIsNewer = installedIsNewer
        self.note = note
        self.wasPlaceholderInSet = wasPlaceholderInSet
        self.kind = kind
    }

    public var isInstalled: Bool { status == .installed }

    public var installedFormats: [ALSPluginFormat] {
        PluginFormatLabel.sorted(installed.map(\.format))
    }

    public var installedVersions: [String] {
        var seen = Set<String>()
        return installed.compactMap(\.version).filter { seen.insert($0).inserted }
    }
}

/// Decides whether each plugin a set uses is installed, missing, or an older version.
///
/// Order of evidence, strongest first: Audio Unit component codes, VST3 class ID,
/// normalised name in the same format, normalised name in another format. Only when
/// all of those fail does the product-family check run, and it can only downgrade a
/// hard "Missing" to an amber "Older version" — it never claims a plugin is installed.
public struct PluginMatcher: Sendable {
    public let index: InstalledPluginIndex

    public init(index: InstalledPluginIndex) {
        self.index = index
    }

    public init(installed: [InstalledPluginDescriptor]) {
        self.init(index: InstalledPluginIndex(installed))
    }

    public func match(_ identity: ALSPluginIdentity) -> PluginMatch {
        let placeholder = identity.isPlaceholder == true
        let nameKey = PluginNameKey.exact(identity.name)

        var exact: [InstalledPluginDescriptor] = []
        var exactKind = PluginMatchKind.none

        if let codes = PluginAudioUnitCodes(
            type: identity.componentType,
            subType: identity.componentSubType,
            manufacturer: identity.componentManufacturer
        ), identity.format == .audioUnit {
            exact = index.descriptors(forCodes: codes)
            if !exact.isEmpty { exactKind = .audioUnitCodes }
        }

        if exactKind == .none, identity.format == .vst3, let uid = identity.uid {
            exact = index.descriptors(forClassID: uid)
            if !exact.isEmpty { exactKind = .vst3ClassID }
        }

        let byName = nameMatches(for: identity)
        let combined = Self.union(exact, byName)

        if exactKind != .none {
            return PluginMatch(
                identity: identity,
                status: .installed,
                matchKind: exactKind,
                installed: combined,
                wasPlaceholderInSet: placeholder,
                kind: kind(for: identity, installed: combined)
            )
        }

        if !byName.isEmpty {
            let sameFormat = byName.contains { $0.format == identity.format }
            return PluginMatch(
                identity: identity,
                status: .installed,
                matchKind: sameFormat ? .name : .nameOtherFormat,
                installed: combined,
                wasPlaceholderInSet: placeholder,
                kind: kind(for: identity, installed: combined)
            )
        }

        // Nothing is installed under this name. With no identifier left to try, an
        // unnamed device cannot be called missing without guessing.
        guard !nameKey.isEmpty else {
            return PluginMatch(
                identity: identity,
                status: .unknown,
                matchKind: .none,
                wasPlaceholderInSet: placeholder,
                kind: kind(for: identity, installed: [])
            )
        }

        if let family = familyMatch(for: identity) {
            return PluginMatch(
                identity: identity,
                status: .olderVersion,
                matchKind: .productFamily,
                familyAlternatives: family.descriptors,
                installedIsNewer: family.installedIsNewer,
                note: family.note,
                wasPlaceholderInSet: placeholder,
                kind: kind(for: identity, installed: family.descriptors)
            )
        }

        return PluginMatch(
            identity: identity,
            status: .missing,
            matchKind: .none,
            wasPlaceholderInSet: placeholder,
            kind: kind(for: identity, installed: [])
        )
    }

    public func match(_ identities: [ALSPluginIdentity]) -> [PluginMatch] {
        identities.map(match)
    }

    // MARK: - Name

    private func nameMatches(for identity: ALSPluginIdentity) -> [InstalledPluginDescriptor] {
        let direct = index.descriptors(named: identity.name)
        if !direct.isEmpty { return direct }
        guard let alias = PluginNameKey.withoutVendorPrefix(
            identity.name,
            vendor: identity.manufacturer
        ) else { return [] }
        return index.descriptors(named: alias)
    }

    // MARK: - Product family

    private struct FamilyMatch {
        var descriptors: [InstalledPluginDescriptor]
        var installedIsNewer: Bool?
        var note: String
    }

    /// Best effort, and deliberately narrow: the same family stem has to be installed
    /// under a *different* version number. The `.als` records no plugin version, so
    /// this is the only version evidence that exists anywhere in the data.
    private func familyMatch(for identity: ALSPluginIdentity) -> FamilyMatch? {
        guard let stem = PluginNameKey.familyStem(identity.name) else { return nil }
        let usedVersion = PluginNameKey.versionToken(identity.name)

        let candidates = index.descriptors(inFamily: stem).filter {
            PluginNameKey.exact($0.name) != PluginNameKey.exact(identity.name)
                && PluginNameKey.versionToken($0.name) != usedVersion
        }
        guard !candidates.isEmpty else { return nil }

        var names: [String] = []
        var seen = Set<String>()
        for candidate in candidates where seen.insert(PluginNameKey.exact(candidate.name)).inserted {
            names.append(candidate.name)
        }

        let installedIsNewer = Self.installedIsNewer(used: identity.name, installed: names)
        return FamilyMatch(
            descriptors: candidates,
            installedIsNewer: installedIsNewer,
            note: Self.familyNote(
                used: identity.name,
                installedNames: names,
                installedIsNewer: installedIsNewer
            )
        )
    }

    /// Compares the trailing version numbers of two product names. This is a name
    /// comparison, never a comparison of installed version strings: those are
    /// inconsistent ("7.0.0.6447") and the set records none to compare them against.
    static func installedIsNewer(used: String, installed: [String]) -> Bool? {
        guard let usedNumber = PluginNameKey.versionToken(used).flatMap(Int.init) else { return nil }
        let numbers = installed.compactMap { PluginNameKey.versionToken($0).flatMap(Int.init) }
        guard let highest = numbers.max() else { return nil }
        if highest == usedNumber { return nil }
        return highest > usedNumber
    }

    static func familyNote(
        used: String,
        installedNames: [String],
        installedIsNewer: Bool?
    ) -> String {
        let list = installedNames.joined(separator: ", ")
        let verb = installedNames.count == 1 ? "is" : "are"
        switch installedIsNewer {
        case true:
            return "\(list) \(verb) installed; the set may need updating."
        case false:
            return "\(list) \(verb) installed, but the set needs \(used)."
        default:
            return "\(list) \(verb) installed, which may be a different version of \(used)."
        }
    }

    // MARK: - Helpers

    private func kind(
        for identity: ALSPluginIdentity,
        installed: [InstalledPluginDescriptor]
    ) -> PluginKind {
        var candidates: [PluginKind] = []
        switch identity.format {
        case .vst3:
            candidates.append(PluginKind.fromVST3DeviceType(identity.deviceType))
        case .audioUnit:
            candidates.append(PluginKind.fromAudioUnitType(identity.componentType))
        case .vst2:
            break
        }
        candidates.append(contentsOf: installed.map(\.kind))
        return PluginKind.resolve(candidates)
    }

    static func union(
        _ first: [InstalledPluginDescriptor],
        _ second: [InstalledPluginDescriptor]
    ) -> [InstalledPluginDescriptor] {
        var result: [InstalledPluginDescriptor] = []
        var seen = Set<String>()
        for descriptor in first + second where seen.insert(descriptor.id).inserted {
            result.append(descriptor)
        }
        return result
    }
}
