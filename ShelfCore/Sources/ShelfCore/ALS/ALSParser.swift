import Foundation

/// Streaming (SAX) reader for Ableton `.als` documents.
///
/// Everything Shelf needs is extracted in a single pass: a real library is ~593 sets
/// of roughly 2 MB of XML each, so building a DOM and querying it repeatedly is not
/// an option. An explicit element stack is kept so every lookup can be anchored to
/// its ancestors — element names such as `Tempo`, `Name`, `ScaleInformation` and
/// `TimeSignature` repeat at many depths and the wrong match is silently plausible.
public enum ALSParser {
    public static func parse(fileURL: URL) throws -> ALSDocument {
        // Read rather than memory-map: sets live on external and network volumes,
        // where a mapped file that disappears mid-parse takes the process down.
        try parse(fileContents: Data(contentsOf: fileURL))
    }

    /// Accepts the bytes of an `.als` file, gzip-compressed or already plain XML.
    public static func parse(fileContents: Data) throws -> ALSDocument {
        try parse(xml: ALSGunzip.decompressIfNeeded(fileContents))
    }

    public static func parse(xml: Data) throws -> ALSDocument {
        let builder = ALSDocumentBuilder()
        let parser = XMLParser(data: xml)
        parser.delegate = builder
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else {
            let error = parser.parserError
            throw ALSParseError.malformedXML(
                line: parser.lineNumber,
                column: parser.columnNumber,
                message: error.map { String(describing: $0) } ?? "unknown"
            )
        }
        guard builder.sawAbletonRoot else { throw ALSParseError.missingAbletonRoot }
        return builder.makeDocument()
    }
}

private let trackElementNames: Set<String> = ["AudioTrack", "MidiTrack", "GroupTrack", "ReturnTrack"]

private func isMainTrackElement(_ name: String) -> Bool {
    // Live 12 calls it MainTrack; Live 10/11 called it MasterTrack.
    name == "MainTrack" || name == "MasterTrack"
}

private struct TrackBuilder {
    var elementName: String
    var id: Int?
    var effectiveName: String?
    var userName: String?
    var trackGroupId: Int?
    var colorIndex: Int?

    func build() -> ALSTrack {
        ALSTrack(
            elementName: elementName,
            kind: ALSTrackKind(elementName: elementName),
            id: id,
            effectiveName: effectiveName,
            userName: userName,
            trackGroupId: trackGroupId,
            colorIndex: colorIndex
        )
    }
}

private struct DeviceBuilder {
    var elementName: String
    var userName: String?
    var location: ALSTrackLocation
    var hasPluginDesc = false
    var plugin: ALSPluginIdentity?
}

private struct PluginInfoBuilder {
    var format: ALSPluginFormat
    var name: String?
    var manufacturer: String?
    var deviceType: Int?
    var isPlaceholder: Bool?
    var componentType: Int?
    var componentSubType: Int?
    var componentManufacturer: Int?
    var uidFields: [Int32?] = [nil, nil, nil, nil]
    var vst2UniqueId: Int?

    func build() -> ALSPluginIdentity {
        switch format {
        case .vst3:
            return ALSPluginIdentity(
                format: .vst3,
                name: name ?? "",
                uid: ALSFourCharCode.vst3UID(uidFields),
                manufacturer: manufacturer,
                deviceType: deviceType,
                isPlaceholder: isPlaceholder
            )
        case .audioUnit:
            let type = componentType.flatMap(ALSFourCharCode.string(from:))
            let subType = componentSubType.flatMap(ALSFourCharCode.string(from:))
            let manufacturerCode = componentManufacturer.flatMap(ALSFourCharCode.string(from:))
            var uid: String?
            if let type, let subType, let manufacturerCode {
                uid = "\(type):\(subType):\(manufacturerCode)"
            }
            return ALSPluginIdentity(
                format: .audioUnit,
                name: name ?? "",
                uid: uid,
                manufacturer: manufacturer,
                componentType: type,
                componentSubType: subType,
                componentManufacturer: manufacturerCode,
                isPlaceholder: isPlaceholder
            )
        case .vst2:
            return ALSPluginIdentity(
                format: .vst2,
                name: name ?? "",
                uid: vst2UniqueId.flatMap { ALSFourCharCode.string(from: $0) ?? String($0) },
                manufacturer: manufacturer,
                isPlaceholder: isPlaceholder
            )
        }
    }
}

public enum ALSFourCharCode {
    /// Live stores AU component codes as *signed* Int32. `UInt32(value)` traps on the
    /// real negative values, so reinterpret the bit pattern instead.
    public static func string(from value: Int) -> String? {
        let bits = UInt32(bitPattern: Int32(truncatingIfNeeded: value))
        var characters = ""
        for shift in stride(from: 24, through: 0, by: -8) {
            let byte = UInt8((bits >> UInt32(shift)) & 0xFF)
            guard byte >= 0x20, byte <= 0x7E else { return nil }
            characters.append(Character(UnicodeScalar(byte)))
        }
        return characters
    }

    /// The VST3 UID is `Fields.0` through `Fields.3` as four big-endian words.
    public static func vst3UID(_ fields: [Int32?]) -> String? {
        guard fields.count == 4 else { return nil }
        var hex = ""
        for field in fields {
            guard let field else { return nil }
            hex += String(format: "%08X", UInt32(bitPattern: field))
        }
        return hex
    }
}

private struct ClipBuilder {
    var kind: ALSClipKind
    var placement: ALSClipPlacement
    var hasArrangerAutomationAncestor: Bool
    var location: ALSTrackLocation
    var name: String?
    var currentStart: Double?
    var currentEnd: Double?
}

private let fileRefFieldNames: Set<String> = [
    "RelativePathType", "RelativePath", "Path", "Type",
    "LivePackName", "LivePackId", "OriginalFileSize", "OriginalCrc", "SourceHint",
]

final class ALSDocumentBuilder: NSObject, XMLParserDelegate {
    private var stack: [String] = []

    private(set) var sawAbletonRoot = false
    private var version = ALSVersion()

    private var tempoAnchored: Double?
    private var tempoFallback: Double?
    private var timeSignatureAnchored: Int?
    private var timeSignatureFallback: Int?

    private var inKey = false
    private var scaleInformation: ALSScaleInformation?
    private var rootScaleDepth: Int?

    private var tracksDepth: Int?
    private var scenesDepth: Int?
    private var sceneCount = 0

    private var containerDepth: Int?
    private var containerLocation: ALSTrackLocation = .unknown
    private var trackBuilder: TrackBuilder?
    private var trackNameDepth: Int?

    private var tracks: [ALSTrack] = []
    private var mainTrack: ALSTrack?
    private var preHearTrack: ALSTrack?

    private var deviceStack: [(depth: Int, index: Int)] = []
    private var devices: [DeviceBuilder] = []
    private var pluginDescDepth: Int?
    private var pluginInfoDepth: Int?
    private var pluginInfo: PluginInfoBuilder?
    private var uidDepth: Int?

    private var clipDepth: Int?
    private var clipBuilder: ClipBuilder?
    private var clips: [ClipBuilder] = []

    private var fileRefDepth: Int?
    private var sampleRefBuilder: ALSSampleRef?
    private var sampleRefs: [ALSSampleRef] = []
    private var nonSampleFileRefCount = 0

    private var isDirectChildOfLiveSet: Bool {
        stack.count == 2 && stack[0] == "Ableton" && stack[1] == "LiveSet"
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        let depth = stack.count
        let value = attributes["Value"]

        if depth == 0 {
            if elementName == "Ableton" {
                sawAbletonRoot = true
                version = ALSVersion(
                    majorVersion: attributes["MajorVersion"],
                    minorVersion: attributes["MinorVersion"],
                    schemaChangeCount: attributes["SchemaChangeCount"],
                    creator: attributes["Creator"],
                    revision: attributes["Revision"]
                )
            }
            stack.append(elementName)
            return
        }

        startTempoAndTimeSignature(elementName, value: value)
        startKey(elementName, depth: depth, value: value)
        startTracksAndScenes(elementName, depth: depth, attributes: attributes, value: value)
        startDevices(elementName, depth: depth, value: value)
        startClips(elementName, depth: depth, value: value)
        startFileRefs(elementName, depth: depth, value: value)

        stack.append(elementName)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        guard !stack.isEmpty else { return }
        let depth = stack.count - 1
        stack.removeLast()

        if depth == fileRefDepth {
            if let sampleRefBuilder { sampleRefs.append(sampleRefBuilder) }
            self.sampleRefBuilder = nil
            fileRefDepth = nil
        }
        if depth == clipDepth {
            if let clipBuilder { clips.append(clipBuilder) }
            self.clipBuilder = nil
            clipDepth = nil
        }
        if depth == uidDepth { uidDepth = nil }
        if depth == pluginInfoDepth {
            if let pluginInfo, let top = deviceStack.last {
                devices[top.index].plugin = pluginInfo.build()
            }
            self.pluginInfo = nil
            pluginInfoDepth = nil
        }
        if depth == pluginDescDepth { pluginDescDepth = nil }
        if let top = deviceStack.last, top.depth == depth { deviceStack.removeLast() }
        if depth == trackNameDepth { trackNameDepth = nil }
        if depth == containerDepth {
            finishTrackContainer()
            containerDepth = nil
            containerLocation = .unknown
        }
        if depth == tracksDepth { tracksDepth = nil }
        if depth == scenesDepth { scenesDepth = nil }
        if depth == rootScaleDepth { rootScaleDepth = nil }
    }

    // MARK: - Tempo and time signature

    private func startTempoAndTimeSignature(_ elementName: String, value: String?) {
        guard elementName == "Manual", let value, stack.count >= 2 else { return }
        let n = stack.count
        let parent = stack[n - 1]
        guard parent == "Tempo" || parent == "TimeSignature" else { return }

        // Anchored path: Ableton/LiveSet/{MainTrack|MasterTrack}/DeviceChain/Mixer/{Tempo|TimeSignature}/Manual
        let isAnchored = n == 6
            && stack[0] == "Ableton"
            && stack[1] == "LiveSet"
            && isMainTrackElement(stack[2])
            && stack[3] == "DeviceChain"
            && stack[4] == "Mixer"

        // Fallback for an unfamiliar layout: a Tempo/TimeSignature with a Manual child
        // somewhere under the main track. Scene tempos carry @Value directly and have
        // no Manual child, so they can never match this.
        let isUnderMainTrack = stack.contains(where: isMainTrackElement)

        if parent == "Tempo" {
            guard let tempo = Double(value) else { return }
            if isAnchored {
                tempoAnchored = tempo
            } else if isUnderMainTrack, tempoFallback == nil {
                tempoFallback = tempo
            }
        } else {
            guard let encoded = Int(value) else { return }
            if isAnchored {
                timeSignatureAnchored = encoded
            } else if isUnderMainTrack, timeSignatureFallback == nil {
                timeSignatureFallback = encoded
            }
        }
    }

    // MARK: - Key

    private func startKey(_ elementName: String, depth: Int, value: String?) {
        if elementName == "InKey", isDirectChildOfLiveSet {
            inKey = (value == "true")
            return
        }
        if elementName == "ScaleInformation", isDirectChildOfLiveSet {
            rootScaleDepth = depth
            if scaleInformation == nil { scaleInformation = ALSScaleInformation() }
            return
        }
        guard let rootScaleDepth, depth == rootScaleDepth + 1, let value else { return }
        switch elementName {
        case "Root":
            scaleInformation?.root = Int(value)
        case "RootNote":
            if scaleInformation?.root == nil { scaleInformation?.root = Int(value) }
        case "Name":
            scaleInformation?.rawName = value
            scaleInformation?.nameIndex = Int(value)
        default:
            break
        }
    }

    // MARK: - Tracks and scenes

    private func startTracksAndScenes(
        _ elementName: String,
        depth: Int,
        attributes: [String: String],
        value: String?
    ) {
        if isDirectChildOfLiveSet {
            switch elementName {
            case "Tracks":
                tracksDepth = depth
                return
            case "Scenes":
                scenesDepth = depth
                return
            case "MainTrack", "MasterTrack", "PreHearTrack":
                containerDepth = depth
                containerLocation = elementName == "PreHearTrack" ? .preHearTrack : .mainTrack
                trackBuilder = TrackBuilder(elementName: elementName, id: attributes["Id"].flatMap { Int($0) })
                return
            default:
                break
            }
        }

        if let scenesDepth, depth == scenesDepth + 1, elementName == "Scene" {
            sceneCount += 1
            return
        }

        // Every element child of LiveSet/Tracks is a track, including return tracks.
        if let tracksDepth, depth == tracksDepth + 1 {
            containerDepth = depth
            containerLocation = .track(index: tracks.count)
            trackBuilder = TrackBuilder(elementName: elementName, id: attributes["Id"].flatMap { Int($0) })
            tracks.append(
                ALSTrack(elementName: elementName, kind: ALSTrackKind(elementName: elementName))
            )
            return
        }

        guard trackBuilder != nil, let containerDepth else { return }
        if depth == containerDepth + 1 {
            switch elementName {
            case "Name":
                trackNameDepth = depth
            case "TrackGroupId":
                trackBuilder?.trackGroupId = value.flatMap { Int($0) }
            case "Color":
                trackBuilder?.colorIndex = value.flatMap { Int($0) }
            default:
                break
            }
            return
        }
        if let trackNameDepth, depth == trackNameDepth + 1 {
            switch elementName {
            case "EffectiveName": trackBuilder?.effectiveName = value
            case "UserName": trackBuilder?.userName = value
            default: break
            }
        }
    }

    private func finishTrackContainer() {
        guard let builder = trackBuilder else { return }
        trackBuilder = nil
        let track = builder.build()
        switch containerLocation {
        case .track(let index):
            if tracks.indices.contains(index) { tracks[index] = track }
        case .mainTrack:
            mainTrack = track
        case .preHearTrack:
            preHearTrack = track
        case .unknown:
            break
        }
    }

    // MARK: - Devices and plugins

    private func startDevices(_ elementName: String, depth: Int, value: String?) {
        // Devices nest (racks), and the walk is naturally recursive: any element whose
        // parent is a `Devices` list is a device.
        if stack.last == "Devices" {
            deviceStack.append((depth: depth, index: devices.count))
            devices.append(DeviceBuilder(elementName: elementName, location: containerLocation))
            return
        }

        guard let top = deviceStack.last else { return }

        if depth == top.depth + 1 {
            if elementName == "UserName" {
                devices[top.index].userName = value
            } else if elementName == "PluginDesc" {
                devices[top.index].hasPluginDesc = true
                pluginDescDepth = depth
            }
            return
        }

        if let pluginDescDepth, depth == pluginDescDepth + 1 {
            switch elementName {
            case "Vst3PluginInfo":
                pluginInfoDepth = depth
                pluginInfo = PluginInfoBuilder(format: .vst3)
            case "AuPluginInfo":
                pluginInfoDepth = depth
                pluginInfo = PluginInfoBuilder(format: .audioUnit)
            case "VstPluginInfo":
                pluginInfoDepth = depth
                pluginInfo = PluginInfoBuilder(format: .vst2)
            default:
                break
            }
            return
        }

        guard let pluginInfoDepth, pluginInfo != nil else { return }

        if depth == pluginInfoDepth + 1 {
            switch elementName {
            case "Name": pluginInfo?.name = value
            case "PlugName": pluginInfo?.name = value
            case "Manufacturer": pluginInfo?.manufacturer = value
            case "DeviceType": pluginInfo?.deviceType = value.flatMap { Int($0) }
            case "IsPlaceholderDevice": pluginInfo?.isPlaceholder = value.map { $0 == "true" }
            case "ComponentType": pluginInfo?.componentType = value.flatMap { Int($0) }
            case "ComponentSubType": pluginInfo?.componentSubType = value.flatMap { Int($0) }
            case "ComponentManufacturer": pluginInfo?.componentManufacturer = value.flatMap { Int($0) }
            case "UniqueId": pluginInfo?.vst2UniqueId = value.flatMap { Int($0) }
            case "Uid":
                // The direct Uid child only: a second one lives under Preset/Vst3Preset.
                uidDepth = depth
            default:
                break
            }
            return
        }

        if let uidDepth, depth == uidDepth + 1, elementName.hasPrefix("Fields.") {
            let suffix = elementName.dropFirst("Fields.".count)
            guard let index = Int(suffix), (0..<4).contains(index),
                  let value, let field = Int32(value) else { return }
            pluginInfo?.uidFields[index] = field
        }
    }

    // MARK: - Clips

    private func startClips(_ elementName: String, depth: Int, value: String?) {
        if elementName == "AudioClip" || elementName == "MidiClip" {
            var isSession = false
            var isGroove = false
            var hasArranger = false
            for ancestor in stack {
                switch ancestor {
                case "ClipSlot": isSession = true
                case "GroovePool": isGroove = true
                case "ArrangerAutomation": hasArranger = true
                default: break
                }
            }
            let placement: ALSClipPlacement = isSession ? .session : (isGroove ? .groove : .arrangement)
            clipDepth = depth
            clipBuilder = ClipBuilder(
                kind: elementName == "AudioClip" ? .audio : .midi,
                placement: placement,
                hasArrangerAutomationAncestor: hasArranger,
                location: containerLocation
            )
            return
        }

        guard let clipDepth, depth == clipDepth + 1, let value else { return }
        switch elementName {
        case "CurrentStart": clipBuilder?.currentStart = Double(value)
        case "CurrentEnd": clipBuilder?.currentEnd = Double(value)
        case "Name": clipBuilder?.name = value
        default: break
        }
    }

    // MARK: - Samples

    private func startFileRefs(_ elementName: String, depth: Int, value: String?) {
        if elementName == "FileRef" {
            fileRefDepth = depth
            // Allowlist on the immediate parent. A blocklist of wrapper element names
            // never matches, because preset refs nest their FileRef two levels down.
            if stack.last == "SampleRef" {
                sampleRefBuilder = ALSSampleRef()
            } else {
                sampleRefBuilder = nil
                nonSampleFileRefCount += 1
            }
            return
        }

        guard let fileRefDepth, depth == fileRefDepth + 1,
              sampleRefBuilder != nil, fileRefFieldNames.contains(elementName) else { return }
        let value = value ?? ""
        switch elementName {
        case "RelativePathType": sampleRefBuilder?.relativePathType = Int(value)
        case "RelativePath": sampleRefBuilder?.relativePath = value
        case "Path": sampleRefBuilder?.path = value
        case "Type": sampleRefBuilder?.type = Int(value)
        case "LivePackName": sampleRefBuilder?.livePackName = value
        case "LivePackId": sampleRefBuilder?.livePackId = value
        case "OriginalFileSize": sampleRefBuilder?.originalFileSize = Int64(value)
        case "OriginalCrc": sampleRefBuilder?.originalCrc = Int(value)
        case "SourceHint": sampleRefBuilder?.sourceHint = value
        default: break
        }
    }

    // MARK: - Result

    func makeDocument() -> ALSDocument {
        func name(for location: ALSTrackLocation) -> String? {
            switch location {
            case .track(let index): return tracks.indices.contains(index) ? tracks[index].name : nil
            case .mainTrack: return mainTrack?.name
            case .preHearTrack: return preHearTrack?.name
            case .unknown: return nil
            }
        }

        let builtDevices = devices.map { device in
            ALSDevice(
                elementName: device.elementName,
                userName: device.userName,
                location: device.location,
                trackName: name(for: device.location),
                hasPluginDesc: device.hasPluginDesc,
                plugin: device.plugin
            )
        }

        var pluginOrder: [String] = []
        var pluginsByKey: [String: ALSPlugin] = [:]
        for device in builtDevices {
            guard let identity = device.plugin else { continue }
            let key = identity.deduplicationKey
            let instance = ALSPluginInstance(location: device.location, trackName: device.trackName)
            if pluginsByKey[key] != nil {
                pluginsByKey[key]?.instances.append(instance)
            } else {
                pluginOrder.append(key)
                pluginsByKey[key] = ALSPlugin(identity: identity, instances: [instance])
            }
        }

        let builtClips = clips.map { clip in
            ALSClip(
                kind: clip.kind,
                placement: clip.placement,
                name: clip.name,
                currentStart: clip.currentStart,
                currentEnd: clip.currentEnd,
                location: clip.location,
                trackName: name(for: clip.location),
                hasArrangerAutomationAncestor: clip.hasArrangerAutomationAncestor
            )
        }

        let encodedTimeSignature = timeSignatureAnchored ?? timeSignatureFallback

        return ALSDocument(
            version: version,
            tempo: tempoAnchored ?? tempoFallback,
            timeSignature: encodedTimeSignature.flatMap { ALSTimeSignature(encodedValue: $0) },
            inKey: inKey,
            scaleInformation: scaleInformation,
            tracks: tracks,
            mainTrack: mainTrack,
            preHearTrack: preHearTrack,
            sceneCount: sceneCount,
            clips: builtClips,
            devices: builtDevices,
            plugins: pluginOrder.compactMap { pluginsByKey[$0] },
            sampleRefs: sampleRefs,
            nonSampleFileRefCount: nonSampleFileRefCount
        )
    }
}
