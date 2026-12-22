import AudioToolbox
import Foundation

/// One entry of the system AudioComponent registry.
///
/// The registry is readable from an unsandboxed process with no entitlement and no
/// app bundle, but it exposes no bundle path — that comes from the `Info.plist` join.
public struct AudioUnitComponent: Sendable, Hashable {
    public let codes: AudioComponentCodes
    /// As reported by `AudioComponentCopyName`, conventionally "Manufacturer: Product".
    public let fullName: String
    public let version: AudioUnitVersion
    public let flags: UInt32

    public init(codes: AudioComponentCodes, fullName: String, version: AudioUnitVersion, flags: UInt32) {
        self.codes = codes
        self.fullName = fullName
        self.version = version
        self.flags = flags
    }

    private var nameParts: (manufacturer: String?, product: String) {
        guard let range = fullName.range(of: ": ") else { return (nil, fullName) }
        let manufacturer = String(fullName[fullName.startIndex..<range.lowerBound])
        let product = String(fullName[range.upperBound...])
        if manufacturer.isEmpty || product.isEmpty { return (nil, fullName) }
        return (manufacturer, product)
    }

    public var manufacturerName: String? { nameParts.manufacturer }
    public var productName: String { nameParts.product }
    public var isApple: Bool { codes.isApple }
}

public enum AudioUnitRegistry {
    /// Enumerates every registered component. Synchronous and fast (hundreds of
    /// entries), but it does touch the system registry, so callers should not run it
    /// on an interactive thread.
    public static func components() -> [AudioUnitComponent] {
        var searchDescription = AudioComponentDescription(
            componentType: 0,
            componentSubType: 0,
            componentManufacturer: 0,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        var result: [AudioUnitComponent] = []
        var current = AudioComponentFindNext(nil, &searchDescription)

        while let component = current {
            var description = AudioComponentDescription()
            if AudioComponentGetDescription(component, &description) == noErr {
                var packedVersion: UInt32 = 0
                _ = AudioComponentGetVersion(component, &packedVersion)

                var nameRef: Unmanaged<CFString>?
                let nameStatus = AudioComponentCopyName(component, &nameRef)
                let name: String
                if nameStatus == noErr, let nameRef {
                    name = nameRef.takeRetainedValue() as String
                } else {
                    name = ""
                }

                result.append(
                    AudioUnitComponent(
                        codes: AudioComponentCodes(
                            type: description.componentType,
                            subType: description.componentSubType,
                            manufacturer: description.componentManufacturer
                        ),
                        fullName: name,
                        version: AudioUnitVersion(packed: packedVersion),
                        flags: description.componentFlags
                    )
                )
            }
            current = AudioComponentFindNext(component, &searchDescription)
        }

        return result
    }
}
