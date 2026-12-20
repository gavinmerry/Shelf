/// How a channel contributes to the BS.1770 loudness sum.
public enum ChannelRole: Sendable, Hashable {
    /// Left, right, centre and any other front channel: weight 1.0.
    case standard
    /// Left/right surround: weight 1.41.
    case surround
    /// LFE: excluded from the measurement entirely.
    case lfe

    public var loudnessWeight: Double {
        switch self {
        case .standard: 1.0
        case .surround: 1.41
        case .lfe: 0.0
        }
    }
}

public struct AudioFormat: Sendable, Hashable {
    public let sampleRate: Double
    public let channelRoles: [ChannelRole]

    public var channelCount: Int { channelRoles.count }

    public init(sampleRate: Double, channelCount: Int) {
        self.init(sampleRate: sampleRate, channelRoles: AudioFormat.defaultRoles(channelCount: channelCount))
    }

    public init(sampleRate: Double, channelRoles: [ChannelRole]) {
        precondition(sampleRate > 0, "sampleRate must be positive")
        precondition(!channelRoles.isEmpty, "a format needs at least one channel")
        self.sampleRate = sampleRate
        self.channelRoles = channelRoles
    }

    /// Standard layouts in the channel order AVFoundation hands back.
    public static func defaultRoles(channelCount: Int) -> [ChannelRole] {
        precondition(channelCount > 0, "channelCount must be positive")
        switch channelCount {
        case 1, 2, 3: return Array(repeating: .standard, count: channelCount)
        case 4: return [.standard, .standard, .surround, .surround]
        case 5: return [.standard, .standard, .standard, .surround, .surround]
        case 6: return [.standard, .standard, .standard, .lfe, .surround, .surround]
        default: return Array(repeating: .standard, count: channelCount)
        }
    }
}
