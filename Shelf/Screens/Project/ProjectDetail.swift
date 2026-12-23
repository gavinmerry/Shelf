import Foundation
import ShelfCore

/// Everything the project page needs that `AppModel` does not pre-load (DESIGN.md §3.2).
///
/// Read in one pass off the main actor by `ProjectDetailLoader`, including a fresh parse of the
/// current `.als`: per-track names, types, clip counts and device lists have no table of their
/// own, so they cannot come from the database.
struct ProjectDetail: Sendable {
    /// Newest first.
    var versions: [SetVersion] = []
    var currentSet: SetFileRecord?
    var tracks: [ProjectTrackRow] = []
    var groupTrackCount = 0
    var returnTrackCount = 0
    /// Distinct names of devices in the current set that carry no `PluginDesc`, i.e. Live's
    /// own. Counted by name because the parser flattens rack contents, so five drum cells in
    /// one Drum Rack are five device elements but one thing the user put there.
    var liveDeviceNames: [String] = []
    var parseFailure: String?

    /// Newest first, ready for the Bounces panel's tab strip.
    var bounces: [BouncePanelItem] = []

    var sampleCounts: [SampleRefRecord.Status: Int] = [:]
    var inProjectSampleBytes: Int64 = 0
    /// Deduplicated by (name, uid), instance counts summed.
    var pluginUses: [PluginUseRecord] = []

    /// Live's `Backup/` is skipped by default (`SettingsKeys.skipLiveBackupFolders`), in which
    /// case Shelf has no auto-saves to list and says so rather than implying there are none.
    var skipsLiveBackupFolders = true
    var isLoaded = false

    /// Samples the set actually references, ignoring empty slots.
    var sampleCount: Int {
        sampleCounts
            .filter { $0.key != .unspecified }
            .reduce(0) { $0 + $1.value }
    }

    var missingSampleCount: Int { sampleCounts[.missing] ?? 0 }
    var librarySampleCount: Int { sampleCounts[.library] ?? 0 }
    var packSampleCount: Int { sampleCounts[.pack] ?? 0 }
    var inProjectSampleCount: Int { sampleCounts[.inProject] ?? 0 }
}

/// One `.als` in the project folder or in `Backup/`, with the facts DESIGN.md §4.5 diffs.
struct SetVersion: Identifiable, Sendable, Equatable {
    var id: Int64
    var fileName: String
    var isBackup: Bool
    var isCurrent: Bool
    /// From the `Backup/` file name for auto-saves, from the file's mtime otherwise.
    var savedAt: Date?
    var liveVersion: String?
    var tempo: Double?
    var trackCount: Int?
    var sceneCount: Int?
    /// Unique plugin names, deduplicated by (name, uid) first.
    var pluginNames: [String] = []
    /// The one-line "what changed", filled in by `SetVersionSummary`.
    var summary: String?

    var hasParsedFacts: Bool {
        liveVersion != nil || tempo != nil || trackCount != nil || sceneCount != nil
    }

    /// `Ableton Live 12.4.17` → `12.4.17`. Only `Creator` distinguishes point releases.
    var shortLiveVersion: String? {
        guard let last = liveVersion?.split(separator: " ").last,
              let first = last.first, first.isNumber
        else { return liveVersion }
        return String(last)
    }
}

struct ProjectTrackRow: Identifiable, Sendable, Equatable {
    var id: Int
    var name: String
    var kind: ALSTrackKind
    /// `TrackGroupId` is −1 for ungrouped tracks; anything else means this row is a child.
    var isGrouped: Bool
    var clipCount: Int
    var deviceNames: [String]
    /// Third-party plugin names on this track, for the missing-plugin check.
    var pluginNames: [String]
}

struct ProjectDetailLoader: Sendable {
    /// How many versions back Shelf reads plugin lists for. A project with hundreds of
    /// auto-saves would otherwise issue hundreds of queries to fill a panel showing eight rows.
    static let versionLimit = 40

    let database: ShelfDatabase

    func load(projectID: Int64) async throws -> ProjectDetail {
        var detail = ProjectDetail()
        let library = database.library

        detail.skipsLiveBackupFolders =
            (try? await database.settings.value(for: SettingsKeys.skipLiveBackupFolders)) ?? true

        let sets = try await library.sets(projectID: projectID)
        let current = try await library.currentSet(projectID: projectID)
        detail.currentSet = current

        detail.versions = try await versions(sets: sets, currentSetID: current?.id, library: library)
        detail.bounces = BouncePanelItem.items(from: try await library.bounces(projectID: projectID))

        if let setID = current?.id {
            detail.pluginUses = Self.deduplicated(try await library.pluginUses(setID: setID))
            let samples = try await library.samples(setID: setID)
            detail.sampleCounts = Self.counts(of: samples)
            detail.inProjectSampleBytes = Self.inProjectBytes(of: samples)
        }

        if let current {
            do {
                let document = try ALSParser.parse(fileURL: URL(fileURLWithPath: current.path))
                detail.tracks = Self.trackRows(of: document)
                detail.groupTrackCount = document.tracks.filter { $0.kind == .group }.count
                detail.returnTrackCount = document.tracks.filter { $0.kind == .returnTrack }.count
                detail.liveDeviceNames = Self.distinctNames(
                    of: document.devices.filter { !$0.isPlugin }, sorted: true)
            } catch {
                detail.parseFailure = error.localizedDescription
            }
        }

        detail.isLoaded = true
        return detail
    }

    // MARK: - Versions

    private func versions(
        sets: [SetFileRecord],
        currentSetID: Int64?,
        library: LibraryStore
    ) async throws -> [SetVersion] {
        let ordered = sets
            .map { (set: $0, savedAt: Self.savedAt(of: $0)) }
            .sorted { Self.isOlder($0, than: $1) }
            .suffix(Self.versionLimit)

        var built: [SetVersion] = []
        built.reserveCapacity(ordered.count)

        for entry in ordered {
            guard let id = entry.set.id else { continue }
            let uses = Self.deduplicated((try? await library.pluginUses(setID: id)) ?? [])
            var version = SetVersion(
                id: id,
                fileName: (entry.set.path as NSString).lastPathComponent,
                isBackup: entry.set.isBackup,
                isCurrent: id == currentSetID,
                savedAt: entry.savedAt,
                liveVersion: entry.set.liveVersion,
                tempo: entry.set.tempo,
                trackCount: entry.set.trackCount,
                sceneCount: entry.set.sceneCount,
                pluginNames: Self.uniqueNames(of: uses))
            version.summary = SetVersionSummary.summary(for: version, previous: built.last)
            built.append(version)
        }

        return built.reversed()
    }

    /// Auto-backups are ordered by the timestamp Live writes into the file name, never by set
    /// name: Live names a backup after whatever the set was called at the time (DESIGN.md §4.1).
    static func savedAt(of set: SetFileRecord) -> Date? {
        let fileName = (set.path as NSString).lastPathComponent
        if set.isBackup,
           let parsed = BackupFileName.parse(fileName),
           let date = parsed.stamp.date(in: .current) {
            return date
        }
        return set.mtime > 0 ? Date(timeIntervalSince1970: set.mtime) : nil
    }

    private static func isOlder(
        _ lhs: (set: SetFileRecord, savedAt: Date?),
        than rhs: (set: SetFileRecord, savedAt: Date?)
    ) -> Bool {
        switch (lhs.savedAt, rhs.savedAt) {
        case let (left?, right?) where left != right: return left < right
        case (nil, _?): return true
        case (_?, nil): return false
        default: return lhs.set.path < rhs.set.path
        }
    }

    // MARK: - Plugins

    /// One fixture backup holds Serum 2 as two separate devices, so rows can repeat an identity.
    static func deduplicated(_ uses: [PluginUseRecord]) -> [PluginUseRecord] {
        var order: [String] = []
        var merged: [String: PluginUseRecord] = [:]
        for use in uses {
            let key = "\(use.name)\u{1}\(use.uidOrCodes ?? "")"
            if var existing = merged[key] {
                existing.count += use.count
                merged[key] = existing
            } else {
                merged[key] = use
                order.append(key)
            }
        }
        return order.compactMap { merged[$0] }
    }

    static func uniqueNames(of uses: [PluginUseRecord]) -> [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for use in uses where seen.insert(use.name.lowercased()).inserted {
            names.append(use.name)
        }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Samples

    private static func counts(of samples: [SampleRefRecord]) -> [SampleRefRecord.Status: Int] {
        samples.reduce(into: [:]) { counts, sample in
            counts[sample.status, default: 0] += 1
        }
    }

    /// The real size on disk where Shelf can read it, falling back to the size the `.als`
    /// recorded. Rows are already one per unique file, so nothing is counted twice.
    private static func inProjectBytes(of samples: [SampleRefRecord]) -> Int64 {
        samples.reduce(into: Int64(0)) { total, sample in
            guard sample.status == .inProject else { return }
            if let path = sample.resolvedPath, let size = fileSize(atPath: path) {
                total += size
            } else {
                total += sample.originalSize ?? 0
            }
        }
    }

    private static func fileSize(atPath path: String) -> Int64? {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.fileSizeKey])
        return values?.fileSize.map(Int64.init)
    }

    // MARK: - Tracks

    /// Device-chain order is meaningful, so names stay in the order the `.als` lists them
    /// unless the caller is building an unordered summary.
    static func distinctNames(of devices: [ALSDevice], sorted: Bool = false) -> [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for device in devices where seen.insert(device.displayName.lowercased()).inserted {
            names.append(device.displayName)
        }
        guard sorted else { return names }
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    static func trackRows(of document: ALSDocument) -> [ProjectTrackRow] {
        var clipCounts: [Int: Int] = [:]
        for clip in document.clips where clip.placement != .groove {
            guard case let .track(index) = clip.location else { continue }
            clipCounts[index, default: 0] += 1
        }

        // The parser flattens rack contents into the track's device list, so a Drum Rack with
        // five pads contributes five `DrumCell` elements. The track row names each device
        // once; the rack's own internals are not something the user placed separately.
        var devices: [Int: [ALSDevice]] = [:]
        for device in document.devices {
            guard case let .track(index) = device.location else { continue }
            devices[index, default: []].append(device)
        }

        return document.tracks.enumerated().map { index, track in
            let onTrack = devices[index] ?? []
            return ProjectTrackRow(
                id: index,
                name: track.name,
                kind: track.kind,
                isGrouped: track.isGrouped,
                clipCount: clipCounts[index] ?? 0,
                deviceNames: distinctNames(of: onTrack),
                pluginNames: distinctNames(of: onTrack.filter(\.isPlugin)))
        }
    }
}
