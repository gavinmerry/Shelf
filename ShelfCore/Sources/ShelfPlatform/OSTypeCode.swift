import Foundation

/// Conversions between a Core Audio `OSType` and its four-character spelling.
///
/// `.als` files store these codes as signed `Int32`, so values above 0x7FFFFFFF
/// arrive negative and must be reinterpreted rather than converted.
public enum OSTypeCode {
    public static func string(_ value: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8(truncatingIfNeeded: value >> 24),
            UInt8(truncatingIfNeeded: value >> 16),
            UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value)
        ]
        return String(data: Data(bytes), encoding: .macOSRoman) ?? ""
    }

    public static func string(signed value: Int32) -> String {
        string(UInt32(bitPattern: value))
    }

    /// Returns `nil` unless the text is exactly four MacRoman-representable characters.
    public static func value(_ string: String) -> UInt32? {
        guard let bytes = string.data(using: .macOSRoman), bytes.count == 4 else { return nil }
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    public static func signedValue(_ string: String) -> Int32? {
        value(string).map(Int32.init(bitPattern:))
    }
}

/// An Audio Unit version, packed by Core Audio as `0xMMMMmmbb`.
public struct AudioUnitVersion: Sendable, Hashable, Codable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init(packed: UInt32) {
        major = Int((packed >> 16) & 0xFFFF)
        minor = Int((packed >> 8) & 0xFF)
        patch = Int(packed & 0xFF)
    }

    public var packed: UInt32 {
        (UInt32(major & 0xFFFF) << 16) | (UInt32(minor & 0xFF) << 8) | UInt32(patch & 0xFF)
    }

    public var description: String { "\(major).\(minor).\(patch)" }
}
