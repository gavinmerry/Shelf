import Foundation

/// What the state line on a destination card says (DESIGN.md §3.3).
///
/// The distinction that earns its keep is `.disconnected` against `.missing`. A drive that is
/// simply not plugged in is the resting state of a backup destination and must stay quiet
/// (principle 7); a folder that has gone from a volume which *is* mounted has really been moved or
/// deleted, and the user is the only one who can fix it.
public enum DestinationConnection: Sendable, Equatable, CaseIterable {
    /// The folder is there and Shelf can write into it.
    case connected
    /// Nothing is mounted at the path, or the mount is listed but did not answer. Not an error.
    case disconnected
    /// The folder is there but cannot be written to: a volume mounted read-only, or a share
    /// exported read-only. Said up front rather than discovered file by file halfway through a run.
    case readOnly
    /// The volume answered and the folder is not on it.
    case missing

    /// The card's state line. Sentence case, no trailing full stop, like
    /// `DestinationRejection.message`; "Connected" is the word `design/source/Backups.dc.html` uses.
    public var label: String {
        switch self {
        case .connected: "Connected"
        case .disconnected: "Not connected"
        case .readOnly: "Read-only"
        case .missing: "Folder missing"
        }
    }

    /// Whether a backup, archive or restore may start.
    public var isReady: Bool { self == .connected }

    /// Whether the card should be coloured as trouble rather than left grey (principle 7, "quiet
    /// by default"). Nobody needs an alert because they took a drive to the studio.
    public var needsAttention: Bool { self == .readOnly || self == .missing }
}

/// Everything one probe of one destination folder found out, as a plain value.
///
/// It lives in the portable target although only Darwin code can fill it in, and that is the whole
/// point of the split: `DestinationStatusRules` turns a probe into a card state, so "an unplugged
/// drive is not an error" is a unit test over synthesised values rather than a drive somebody has
/// to unplug halfway through a test run.
public struct DestinationProbe: Sendable, Equatable {
    /// The folder that was probed, as the prober was given it. Checked against
    /// `DestinationRecord.path` before the probe is believed, because a destination can be moved
    /// (`DestinationStore.updatePath`) while a probe of the old folder is still in flight.
    public var path: String
    public var folderExists: Bool
    public var isDirectory: Bool
    /// Writable as things stand: a folder on a read-only mount reports `false` here too.
    public var isWritable: Bool
    /// A volume is mounted at or above `path`. This one fact comes from the mount table alone, so
    /// it is known even when the folder itself cannot be reached.
    public var volumeIsMounted: Bool
    /// The mount point holding `path` (`/`, `/Volumes/Studio T7`), when one does.
    public var volumePath: String?
    /// The volume's own name, which is what the user calls the drive.
    public var volumeName: String?
    /// Only meaningful while `volumeIsMounted`. Carried for the card's icon and for the
    /// local-before-cloud preference when restoring (DESIGN.md §6), never for classification.
    public var volumeIsRemovable: Bool
    public var volumeIsLocal: Bool
    public var totalCapacityBytes: Int64?
    /// What the volume says can still be written. `nil` when it did not report capacity at all,
    /// which is not the same as reporting zero: unknown must never read as full.
    public var availableCapacityBytes: Int64?
    /// The folder, or the volume, did not answer inside the prober's timeout. A dead network mount
    /// stays in the mount table and blocks `stat` for the better part of a minute, so this is a
    /// state the UI will really see.
    public var timedOut: Bool
    /// When the facts were gathered, so a card can say how stale its numbers are.
    public var probedAt: Date

    public init(
        path: String,
        folderExists: Bool = false,
        isDirectory: Bool = false,
        isWritable: Bool = false,
        volumeIsMounted: Bool = false,
        volumePath: String? = nil,
        volumeName: String? = nil,
        volumeIsRemovable: Bool = false,
        volumeIsLocal: Bool = false,
        totalCapacityBytes: Int64? = nil,
        availableCapacityBytes: Int64? = nil,
        timedOut: Bool = false,
        probedAt: Date
    ) {
        self.path = path
        self.folderExists = folderExists
        self.isDirectory = isDirectory
        self.isWritable = isWritable
        self.volumeIsMounted = volumeIsMounted
        self.volumePath = volumePath
        self.volumeName = volumeName
        self.volumeIsRemovable = volumeIsRemovable
        self.volumeIsLocal = volumeIsLocal
        self.totalCapacityBytes = totalCapacityBytes
        self.availableCapacityBytes = availableCapacityBytes
        self.timedOut = timedOut
        self.probedAt = probedAt
    }

    /// No volume holds the path: an unplugged drive or an unmounted share. Everything else is
    /// unknown by construction, because reaching the folder is exactly what was not done.
    public static func unmounted(path: String, probedAt: Date) -> DestinationProbe {
        DestinationProbe(path: path, volumeIsMounted: false, probedAt: probedAt)
    }

    /// A volume holds the path but did not answer in time. Kept apart from `unmounted` because the
    /// two want different words on the card even though both mean "cannot back up right now".
    public static func unresponsive(path: String, volumePath: String, probedAt: Date) -> DestinationProbe {
        DestinationProbe(
            path: path,
            volumeIsMounted: true,
            volumePath: volumePath,
            timedOut: true,
            probedAt: probedAt)
    }
}

/// The answer to "will this fit?" — DESIGN.md §3.7's "free space needed vs available", which both
/// the archive step and the restore step have to show before they start.
public struct DestinationRoom: Sendable, Equatable {
    public enum Verdict: Sendable, Equatable {
        case fits
        case tooTight
        /// The volume did not report capacity, or is not reachable. Deliberately not `tooTight`:
        /// refusing a restore because a share declines to answer would be worse than trying it.
        case unknown
    }

    public var verdict: Verdict
    /// What the caller asked about.
    public var requestedBytes: Int64
    /// `requestedBytes` plus the safety margin: what Shelf insists on seeing free.
    public var neededBytes: Int64
    public var availableBytes: Int64?

    public var fits: Bool { verdict == .fits }

    public init(verdict: Verdict, requestedBytes: Int64, neededBytes: Int64, availableBytes: Int64?) {
        self.verdict = verdict
        self.requestedBytes = requestedBytes
        self.neededBytes = neededBytes
        self.availableBytes = availableBytes
    }
}

/// One destination card's state (DESIGN.md §3.3): what to say, and the numbers behind the bar.
public struct DestinationStatus: Sendable, Equatable {
    public var destinationID: Int64?
    public var connection: DestinationConnection
    public var probe: DestinationProbe

    public init(destinationID: Int64?, connection: DestinationConnection, probe: DestinationProbe) {
        self.destinationID = destinationID
        self.connection = connection
        self.probe = probe
    }

    /// The mount answered too slowly. `connection` is `.disconnected` either way; this says which
    /// kind, so the card can add "not responding" rather than implying the user unplugged
    /// something.
    public var isUnresponsive: Bool { probe.timedOut }

    /// "382 GB of 1 TB used" on the card.
    ///
    /// Clamped at zero because the available figure counts space that could be reclaimed by
    /// purging caches and local snapshots, and so can exceed the plain free space — on an almost
    /// empty volume that arithmetic can otherwise go negative.
    public var usedBytes: Int64? {
        guard let total = probe.totalCapacityBytes, let available = probe.availableCapacityBytes else {
            return nil
        }
        return max(0, total - available)
    }

    /// The fill bar, 0...1.
    public var fractionUsed: Double? {
        guard let total = probe.totalCapacityBytes, total > 0, let used = usedBytes else { return nil }
        return min(1, max(0, Double(used) / Double(total)))
    }

    /// Purely a question about space: a `.readOnly` destination can still report that the bytes
    /// would fit. Callers check `connection.isReady` separately.
    public func room(forBytes bytes: Int64) -> DestinationRoom {
        DestinationStatusRules.room(forBytes: bytes, availableBytes: probe.availableCapacityBytes)
    }
}

/// The judgement half of destination probing (GitHub #19): pure functions over a `DestinationProbe`
/// and the stored row, with no `FileManager` and no disk anywhere near them.
///
/// The facts are gathered in `ShelfPlatform.DestinationProber`, which can touch Darwin; everything
/// that decides what those facts *mean* is here, so every state a card can show — including the
/// unplugged drive and the share that never answers — is reachable from a test with no hardware.
public enum DestinationStatusRules {
    // MARK: - Connection

    /// Nothing here branches on `record.kind`. The kind is how the user filed the folder, not
    /// something Shelf detects (principle 6, and the note on `DestinationKind`): an external drive,
    /// a share and a cloud sync folder are all judged by the same facts, and a card that said
    /// "connected" because of its icon rather than its mount point would be a lie.
    public static func classify(record: DestinationRecord, probe: DestinationProbe) -> DestinationConnection {
        // A probe of another folder is not evidence about this one. `updatePath` can move a
        // destination while a probe of the old path is in flight, and `.disconnected` is the one
        // answer that neither promises space nor raises an alarm.
        guard PathKey.normalise(probe.path) == PathKey.normalise(record.path) else { return .disconnected }
        // Either nothing is mounted at the path, or the mount is listed and will not answer.
        guard probe.volumeIsMounted, !probe.timedOut else { return .disconnected }
        // The volume answered, so an absent folder — or a file where the folder should be — really
        // has gone, and the user has to be told.
        guard probe.folderExists, probe.isDirectory else { return .missing }
        guard probe.isWritable else { return .readOnly }
        return .connected
    }

    public static func status(record: DestinationRecord, probe: DestinationProbe) -> DestinationStatus {
        DestinationStatus(
            destinationID: record.id,
            connection: classify(record: record, probe: probe),
            probe: probe)
    }

    // MARK: - Which mount holds a path

    /// Where macOS mounts everything that is not the boot volume.
    public static let mountPointsFolder = "/Volumes"

    /// The mount point holding `path`, or `nil` when no mounted volume does.
    ///
    /// This is the half of a probe that is safe to run against an unreachable destination: it is
    /// string arithmetic over the mount table, so it costs nothing and cannot block. Longest prefix
    /// wins, so `/Volumes/Studio T7/Backups` is attributed to `/Volumes/Studio T7` rather than to
    /// `/`, and `/Volumes/Studio T7 Spare` is never mistaken for a folder inside
    /// `/Volumes/Studio T7` — which a plain `hasPrefix` gets wrong.
    ///
    /// The `/Volumes` rule is the part worth stating. Every entry there is a mount point by
    /// construction, so a path under `/Volumes/<name>` where `<name>` is not mounted is on an
    /// absent volume, not on the boot volume. Without it an unplugged drive would resolve to `/`,
    /// look mounted, and the empty `/Volumes/<name>` directory left behind would make the
    /// destination read as `.missing`: an alarm for a drive that is merely elsewhere.
    public static func enclosingVolumePath(
        forPath path: String,
        mountedVolumePaths: [String]
    ) -> String? {
        let key = PathKey.normalise(path)
        let mounts = mountedVolumePaths.map(PathKey.normalise)
        if let name = PathKey.relativeComponents(of: key, under: mountPointsFolder)?.first,
           !mounts.contains("\(mountPointsFolder)/\(name)") {
            return nil
        }
        var deepest: String?
        for mount in mounts where contains(mount, key) {
            if deepest == nil || mount.count > deepest!.count { deepest = mount }
        }
        return deepest
    }

    /// `PathKey.relativeComponents` cannot answer this for the root volume — every path under `/`
    /// fails its "`root` then a slash" test — and `/` is the mount a destination in the user's home
    /// folder sits on, so it is handled here rather than worked around at each call site.
    private static func contains(_ mount: String, _ key: String) -> Bool {
        if mount == key { return true }
        if mount == "/" { return key.hasPrefix("/") }
        return PathKey.relativeComponents(of: key, under: mount) != nil
    }

    // MARK: - Free space

    /// The slack Shelf insists on over and above the bytes it is about to write.
    ///
    /// A volume driven to its last bytes does not fail cleanly: writes start failing partway
    /// through, and a half-written object reads like corruption. The floor covers a small job; the
    /// proportional part covers a large one, where the volume's answer was taken furthest ahead of
    /// the last byte written and a share's figure may already have been stale when it was read.
    public static let freeSpaceFloorBytes: Int64 = 1 << 30
    public static let freeSpaceMarginFraction = 0.05

    public static func marginBytes(forBytes bytes: Int64) -> Int64 {
        let proportional = Int64(Double(max(0, bytes)) * freeSpaceMarginFraction)
        return max(freeSpaceFloorBytes, proportional)
    }

    public static func room(forBytes bytes: Int64, availableBytes: Int64?) -> DestinationRoom {
        let requested = max(0, bytes)
        let needed = requested + marginBytes(forBytes: requested)
        guard let availableBytes else {
            return DestinationRoom(
                verdict: .unknown,
                requestedBytes: requested,
                neededBytes: needed,
                availableBytes: nil)
        }
        return DestinationRoom(
            verdict: availableBytes >= needed ? .fits : .tooTight,
            requestedBytes: requested,
            neededBytes: needed,
            availableBytes: availableBytes)
    }
}
