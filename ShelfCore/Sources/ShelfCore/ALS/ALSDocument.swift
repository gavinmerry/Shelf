import Foundation

public struct ALSVersion: Sendable, Equatable {
    public var majorVersion: String?
    public var minorVersion: String?
    public var schemaChangeCount: String?
    public var creator: String?
    public var revision: String?

    public init(
        majorVersion: String? = nil,
        minorVersion: String? = nil,
        schemaChangeCount: String? = nil,
        creator: String? = nil,
        revision: String? = nil
    ) {
        self.majorVersion = majorVersion
        self.minorVersion = minorVersion
        self.schemaChangeCount = schemaChangeCount
        self.creator = creator
        self.revision = revision
    }

    /// `Creator` is the only attribute that distinguishes Live point releases;
    /// `MinorVersion` is identical for 12.4.6 and 12.4.17.
    public var liveVersion: String? {
        guard let creator, let last = creator.split(separator: " ").last else { return nil }
        guard let first = last.first, first.isNumber else { return nil }
        return String(last)
    }
}

public struct ALSTimeSignature: Sendable, Equatable {
    public var encodedValue: Int
    public var numerator: Int
    public var denominator: Int

    /// Live stores the signature as a single integer. The denominator uses
    /// *integer* division: float division of 201 / 99 yields 4.08, not 4.
    public init?(encodedValue: Int) {
        guard encodedValue >= 0 else { return nil }
        let exponent = encodedValue / 99
        guard exponent <= 6 else { return nil }
        self.encodedValue = encodedValue
        self.numerator = encodedValue % 99 + 1
        self.denominator = 1 << exponent
    }

    public var displayName: String { "\(numerator)/\(denominator)" }
}

public struct ALSScaleInformation: Sendable, Equatable {
    public var root: Int?
    public var nameIndex: Int?
    public var rawName: String?

    public init(root: Int? = nil, nameIndex: Int? = nil, rawName: String? = nil) {
        self.root = root
        self.nameIndex = nameIndex
        self.rawName = rawName
    }
}

public struct ALSKey: Sendable, Equatable {
    public var root: Int
    public var rootName: String
    public var scaleName: String
    public var scaleIndex: Int?

    public init(root: Int, rootName: String, scaleName: String, scaleIndex: Int?) {
        self.root = root
        self.rootName = rootName
        self.scaleName = scaleName
        self.scaleIndex = scaleIndex
    }

    public var displayName: String { "\(rootName) \(scaleName)" }
}

public enum ALSTrackKind: String, Sendable, Equatable, CaseIterable {
    case audio
    case midi
    case group
    case returnTrack
    case other

    public init(elementName: String) {
        switch elementName {
        case "AudioTrack": self = .audio
        case "MidiTrack": self = .midi
        case "GroupTrack": self = .group
        case "ReturnTrack": self = .returnTrack
        default: self = .other
        }
    }
}

public struct ALSTrack: Sendable, Equatable {
    public var elementName: String
    public var kind: ALSTrackKind
    public var id: Int?
    public var effectiveName: String?
    public var userName: String?
    public var trackGroupId: Int?
    public var colorIndex: Int?

    public init(
        elementName: String,
        kind: ALSTrackKind,
        id: Int? = nil,
        effectiveName: String? = nil,
        userName: String? = nil,
        trackGroupId: Int? = nil,
        colorIndex: Int? = nil
    ) {
        self.elementName = elementName
        self.kind = kind
        self.id = id
        self.effectiveName = effectiveName
        self.userName = userName
        self.trackGroupId = trackGroupId
        self.colorIndex = colorIndex
    }

    public var name: String {
        if let effectiveName, !effectiveName.isEmpty { return effectiveName }
        if let userName, !userName.isEmpty { return userName }
        return elementName
    }

    public var isGrouped: Bool {
        guard let trackGroupId else { return false }
        return trackGroupId >= 0
    }
}

public enum ALSTrackLocation: Sendable, Hashable {
    case track(index: Int)
    case mainTrack
    case preHearTrack
    case unknown
}

public enum ALSPluginFormat: String, Sendable, Equatable {
    case vst3
    case audioUnit
    case vst2
}

public struct ALSPluginIdentity: Sendable, Hashable {
    public var format: ALSPluginFormat
    public var name: String
    /// VST3: 32 hex characters. AU: `type:subtype:manufacturer`. VST2: unique id, when present.
    public var uid: String?
    public var manufacturer: String?
    /// VST3 only: 1 = instrument, 2 = audio effect.
    public var deviceType: Int?
    public var componentType: String?
    public var componentSubType: String?
    public var componentManufacturer: String?
    public var isPlaceholder: Bool?

    public init(
        format: ALSPluginFormat,
        name: String,
        uid: String? = nil,
        manufacturer: String? = nil,
        deviceType: Int? = nil,
        componentType: String? = nil,
        componentSubType: String? = nil,
        componentManufacturer: String? = nil,
        isPlaceholder: Bool? = nil
    ) {
        self.format = format
        self.name = name
        self.uid = uid
        self.manufacturer = manufacturer
        self.deviceType = deviceType
        self.componentType = componentType
        self.componentSubType = componentSubType
        self.componentManufacturer = componentManufacturer
        self.isPlaceholder = isPlaceholder
    }

    /// The de-duplication key the spec asks for: the same plugin can appear as
    /// several `PluginDevice` elements in one set.
    public var deduplicationKey: String { "\(name)\u{1}\(uid ?? "")" }
}

public struct ALSDevice: Sendable, Equatable {
    public var elementName: String
    public var userName: String?
    public var location: ALSTrackLocation
    public var trackName: String?
    public var hasPluginDesc: Bool
    public var plugin: ALSPluginIdentity?

    public init(
        elementName: String,
        userName: String? = nil,
        location: ALSTrackLocation,
        trackName: String? = nil,
        hasPluginDesc: Bool = false,
        plugin: ALSPluginIdentity? = nil
    ) {
        self.elementName = elementName
        self.userName = userName
        self.location = location
        self.trackName = trackName
        self.hasPluginDesc = hasPluginDesc
        self.plugin = plugin
    }

    /// A device is a third-party plugin if and only if it carries a `PluginDesc` child.
    public var isPlugin: Bool { hasPluginDesc }

    public var displayName: String {
        if let plugin { return plugin.name }
        if let userName, !userName.isEmpty { return userName }
        return elementName
    }
}

public struct ALSPluginInstance: Sendable, Equatable {
    public var location: ALSTrackLocation
    public var trackName: String?

    public init(location: ALSTrackLocation, trackName: String?) {
        self.location = location
        self.trackName = trackName
    }
}

public struct ALSPlugin: Sendable, Equatable {
    public var identity: ALSPluginIdentity
    public var instances: [ALSPluginInstance]

    public init(identity: ALSPluginIdentity, instances: [ALSPluginInstance]) {
        self.identity = identity
        self.instances = instances
    }

    public var name: String { identity.name }
    public var format: ALSPluginFormat { identity.format }
    public var uid: String? { identity.uid }
}

public enum ALSClipPlacement: String, Sendable, Equatable {
    case session
    case arrangement
    case groove
}

public enum ALSClipKind: String, Sendable, Equatable {
    case audio
    case midi
}

public struct ALSClip: Sendable, Equatable {
    public var kind: ALSClipKind
    public var placement: ALSClipPlacement
    public var name: String?
    public var currentStart: Double?
    public var currentEnd: Double?
    public var location: ALSTrackLocation
    public var trackName: String?
    /// Arrangement clips sit under `ArrangerAutomation`; recorded so a caller can
    /// tell a genuine arrangement clip from an unrecognised container.
    public var hasArrangerAutomationAncestor: Bool

    public init(
        kind: ALSClipKind,
        placement: ALSClipPlacement,
        name: String? = nil,
        currentStart: Double? = nil,
        currentEnd: Double? = nil,
        location: ALSTrackLocation = .unknown,
        trackName: String? = nil,
        hasArrangerAutomationAncestor: Bool = false
    ) {
        self.kind = kind
        self.placement = placement
        self.name = name
        self.currentStart = currentStart
        self.currentEnd = currentEnd
        self.location = location
        self.trackName = trackName
        self.hasArrangerAutomationAncestor = hasArrangerAutomationAncestor
    }
}

public struct ALSSampleRef: Sendable, Hashable {
    public var relativePathType: Int?
    public var relativePath: String?
    public var path: String?
    public var type: Int?
    public var livePackName: String?
    public var livePackId: String?
    public var originalFileSize: Int64?
    public var originalCrc: Int?
    public var sourceHint: String?

    public init(
        relativePathType: Int? = nil,
        relativePath: String? = nil,
        path: String? = nil,
        type: Int? = nil,
        livePackName: String? = nil,
        livePackId: String? = nil,
        originalFileSize: Int64? = nil,
        originalCrc: Int? = nil,
        sourceHint: String? = nil
    ) {
        self.relativePathType = relativePathType
        self.relativePath = relativePath
        self.path = path
        self.type = type
        self.livePackName = livePackName
        self.livePackId = livePackId
        self.originalFileSize = originalFileSize
        self.originalCrc = originalCrc
        self.sourceHint = sourceHint
    }

    /// Identity before resolution: two refs to the same file are byte-identical subtrees.
    public var referenceKey: String {
        "\(relativePathType.map(String.init) ?? "-")|\(relativePath ?? "")|\(path ?? "")"
    }

    public var fileName: String? {
        if let path, !path.isEmpty { return (path as NSString).lastPathComponent }
        if let relativePath, !relativePath.isEmpty { return (relativePath as NSString).lastPathComponent }
        return nil
    }

    public var isInsideLivePack: Bool {
        let name = livePackName ?? ""
        let identifier = livePackId ?? ""
        return !name.isEmpty || !identifier.isEmpty
    }
}

public struct ALSDocument: Sendable, Equatable {
    public var version: ALSVersion
    public var tempo: Double?
    public var timeSignature: ALSTimeSignature?
    public var inKey: Bool
    public var scaleInformation: ALSScaleInformation?
    public var tracks: [ALSTrack]
    public var mainTrack: ALSTrack?
    public var preHearTrack: ALSTrack?
    public var sceneCount: Int
    public var clips: [ALSClip]
    public var devices: [ALSDevice]
    public var plugins: [ALSPlugin]
    public var sampleRefs: [ALSSampleRef]
    public var nonSampleFileRefCount: Int

    public init(
        version: ALSVersion = ALSVersion(),
        tempo: Double? = nil,
        timeSignature: ALSTimeSignature? = nil,
        inKey: Bool = false,
        scaleInformation: ALSScaleInformation? = nil,
        tracks: [ALSTrack] = [],
        mainTrack: ALSTrack? = nil,
        preHearTrack: ALSTrack? = nil,
        sceneCount: Int = 0,
        clips: [ALSClip] = [],
        devices: [ALSDevice] = [],
        plugins: [ALSPlugin] = [],
        sampleRefs: [ALSSampleRef] = [],
        nonSampleFileRefCount: Int = 0
    ) {
        self.version = version
        self.tempo = tempo
        self.timeSignature = timeSignature
        self.inKey = inKey
        self.scaleInformation = scaleInformation
        self.tracks = tracks
        self.mainTrack = mainTrack
        self.preHearTrack = preHearTrack
        self.sceneCount = sceneCount
        self.clips = clips
        self.devices = devices
        self.plugins = plugins
        self.sampleRefs = sampleRefs
        self.nonSampleFileRefCount = nonSampleFileRefCount
    }
}

extension ALSDocument {
    public var trackCount: Int { tracks.count }

    public func track(at location: ALSTrackLocation) -> ALSTrack? {
        switch location {
        case .track(let index):
            return tracks.indices.contains(index) ? tracks[index] : nil
        case .mainTrack: return mainTrack
        case .preHearTrack: return preHearTrack
        case .unknown: return nil
        }
    }

    /// The project key, or nil. Nil whenever `InKey` is false or the scale index
    /// is outside the known table: Shelf never guesses a key.
    public var key: ALSKey? {
        guard inKey, let info = scaleInformation, let root = info.root,
              let rootName = ALSScaleTable.rootNoteName(root) else { return nil }
        if let index = info.nameIndex {
            guard let scaleName = ALSScaleTable.scaleName(index) else { return nil }
            return ALSKey(root: root, rootName: rootName, scaleName: scaleName, scaleIndex: index)
        }
        if let raw = info.rawName, !raw.isEmpty {
            return ALSKey(root: root, rootName: rootName, scaleName: raw, scaleIndex: nil)
        }
        return nil
    }

    public func clips(_ placement: ALSClipPlacement) -> [ALSClip] {
        clips.filter { $0.placement == placement }
    }

    public var sessionClipCount: Int { clips.filter { $0.placement == .session }.count }
    public var arrangementClipCount: Int { clips.filter { $0.placement == .arrangement }.count }
    public var grooveClipCount: Int { clips.filter { $0.placement == .groove }.count }

    /// The furthest point the arrangement reaches, in beats. Nil when the set has
    /// no arrangement clips at all — that means "no length", not zero.
    public var arrangementEndBeats: Double? {
        clips.lazy.filter { $0.placement == .arrangement }.compactMap(\.currentEnd).max()
    }

    /// Arrangement length in seconds at the set tempo. Tempo automation is ignored.
    public var arrangementLengthSeconds: Double? {
        guard let beats = arrangementEndBeats, let tempo, tempo > 0 else { return nil }
        return beats / tempo * 60
    }

    public var uniqueSampleRefCount: Int {
        Set(sampleRefs.map(\.referenceKey)).count
    }
}
