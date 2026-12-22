import Foundation
import ShelfCore

/// Synthetic inputs for the matching tests. Nothing here touches the fixture or the
/// developer's real plugin folders, so every expected value is fully controlled.
enum PluginTestData {
    // MARK: - Used (from a set)

    static func usedAudioUnit(
        _ name: String,
        type: String? = "aumf",
        subType: String? = nil,
        manufacturerCode: String? = nil,
        maker: String? = nil,
        placeholder: Bool = false
    ) -> ALSPluginIdentity {
        var uid: String?
        if let type, let subType, let manufacturerCode {
            uid = "\(type):\(subType):\(manufacturerCode)"
        }
        return ALSPluginIdentity(
            format: .audioUnit,
            name: name,
            uid: uid,
            manufacturer: maker,
            componentType: type,
            componentSubType: subType,
            componentManufacturer: manufacturerCode,
            isPlaceholder: placeholder
        )
    }

    static func usedVST3(
        _ name: String,
        uid: String? = nil,
        deviceType: Int? = nil,
        maker: String? = nil,
        placeholder: Bool = false
    ) -> ALSPluginIdentity {
        ALSPluginIdentity(
            format: .vst3,
            name: name,
            uid: uid,
            manufacturer: maker,
            deviceType: deviceType,
            isPlaceholder: placeholder
        )
    }

    static func usedVST2(_ name: String, maker: String? = nil) -> ALSPluginIdentity {
        ALSPluginIdentity(format: .vst2, name: name, manufacturer: maker)
    }

    // MARK: - Installed (what the app passes in)

    static func installedAudioUnit(
        _ name: String,
        type: String = "aumf",
        subType: String,
        manufacturerCode: String,
        vendor: String? = nil,
        version: String? = nil,
        bundlePath: String? = nil
    ) -> InstalledPluginDescriptor {
        InstalledPluginDescriptor(
            format: .audioUnit,
            name: name,
            vendor: vendor,
            version: version,
            bundlePath: bundlePath ?? "/Library/Audio/Plug-Ins/Components/\(name).component",
            componentType: type,
            componentSubType: subType,
            componentManufacturer: manufacturerCode
        )
    }

    static func installedVST3(
        _ name: String,
        vendor: String? = nil,
        version: String? = nil,
        classIDs: [String] = [],
        bundlePath: String? = nil
    ) -> InstalledPluginDescriptor {
        InstalledPluginDescriptor(
            format: .vst3,
            name: name,
            vendor: vendor,
            version: version,
            bundlePath: bundlePath ?? "/Library/Audio/Plug-Ins/VST3/\(name).vst3",
            classIDs: classIDs
        )
    }

    static func installedVST2(
        _ name: String,
        vendor: String? = nil,
        version: String? = nil
    ) -> InstalledPluginDescriptor {
        InstalledPluginDescriptor(
            format: .vst2,
            name: name,
            vendor: vendor,
            version: version,
            bundlePath: "/Library/Audio/Plug-Ins/VST/\(name).vst"
        )
    }

    // MARK: - Use in a set

    /// `onMainTrack` leaves the track name nil on purpose, so the "Master" label
    /// falls out of the location the way it does for `LiveSet/MainTrack`.
    static func use(
        _ identity: ALSPluginIdentity,
        tracks: [String] = [],
        onMainTrack: Bool = false
    ) -> ALSPlugin {
        var instances = tracks.enumerated().map { offset, name in
            ALSPluginInstance(location: .track(index: offset), trackName: name)
        }
        if onMainTrack {
            instances.append(ALSPluginInstance(location: .mainTrack, trackName: nil))
        }
        return ALSPlugin(identity: identity, instances: instances)
    }

    // MARK: - A small installed library

    static let fasterMasterClassID = "5653544D61464D6661737465726D6173"

    static let installedLibrary: [InstalledPluginDescriptor] = [
        installedAudioUnit(
            "Pro-Q 3",
            subType: "FQ3p",
            manufacturerCode: "FabF",
            vendor: "FabFilter",
            version: "3.2.7"
        ),
        installedVST3("Pro-Q 3", vendor: "FabFilter", version: "3.27"),
        installedVST3("FASTERMASTER", version: "1.0", classIDs: [fasterMasterClassID]),
        // Spelled differently from the set's "Phase Plant" on purpose.
        installedVST3("phase  plant", vendor: "Kilohearts", version: "2.2.10"),
        installedVST2("Kickstart 2", version: "2.0.4"),
        installedVST3("Ozone 11", vendor: "iZotope", version: "11.0.0"),
        // Vendor-prefixed bundle name; the set records only "Pro-C 2".
        installedVST3("FabFilter Pro-C 2", vendor: "FabFilter", version: "2.1.2"),
        installedVST3("Pro-R", vendor: "FabFilter", version: "1.1.1"),
        installedVST3("TAL-NoiseMaker", vendor: "TAL", version: "4.6.1"),
        // Found on disk but absent from the AudioComponent registry, hence no version.
        installedAudioUnit("Bundle Only", subType: "bOnl", manufacturerCode: "Test"),
    ]
}
