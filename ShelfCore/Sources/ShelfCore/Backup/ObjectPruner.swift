import Foundation

public enum ObjectPruneError: Error, Equatable, Sendable {
    case destinationUnreachable(path: String)
    /// `snapshots/` or one of its folders exists but would not list. Loud, because an unreadable
    /// folder and an empty one are indistinguishable from the reference set they produce, and the
    /// empty answer is the one that deletes every object on the destination.
    case snapshotsFolderUnreadable(path: String)
    /// A file named exactly as this writer names a manifest, which will not parse. The prune stops
    /// having deleted nothing: a manifest read as "no references" is a manifest whose objects
    /// become sweepable, and that is how a backup tool destroys data (GitHub #25).
    case manifestUnreadable(path: String, underlying: String)
}

/// What a prune would do, or did: which snapshots retention dropped and which objects nothing
/// surviving references. Produced inside the destination lock; see `ObjectPruner.preview`.
public struct ObjectPrunePlan: Sendable, Equatable {
    public struct DroppedSnapshot: Sendable, Equatable {
        public var backupID: String
        /// `snapshots/<backup-id>/<stamp>.json`, spelled by `SnapshotManifestFile.relativePath` so
        /// it matches `SnapshotRecord.manifestPath` and the caller can find the row to delete.
        public var relativePath: String
        public var createdAt: Date
        public var reason: SnapshotRetention.Reason
    }

    public var manifestsRead: Int
    public var snapshotsKept: Int
    public var droppedSnapshots: [DroppedSnapshot]
    /// Every sha256 a surviving manifest mentions, plus `Options.alsoReferenced`.
    public var referencedObjects: Set<String>
    /// In the store and in neither set. Sorted, so a dry run reads the same way twice.
    public var unreferencedObjects: [String]
    /// Names under `snapshots/` that are not manifests — `project.json`, a `.tmp` from an
    /// interrupted write, a `.DS_Store`. Carried so a log can show what was walked past rather
    /// than leaving "ignored silently" as something only the source reveals.
    public var ignoredNames: [String]
}

/// What one prune actually did.
public struct ObjectPruneReport: Sendable, Equatable {
    public var plan: ObjectPrunePlan
    public var manifestsDeleted: [String]
    public var objectsDeleted: Int
    public var bytesReclaimed: Int64
    /// Paths that would not go: a read-only volume, a cloud folder that has the file open, a drive
    /// pulled mid-prune. Reported rather than thrown — one stubborn file should not abandon the
    /// other 20 GB — and an object is only ever deleted when nothing references it, so a prune
    /// that half finishes leaves a destination that is still internally consistent.
    public var failures: [String]
}

/// Deletes the objects no surviving snapshot references, and the manifests retention dropped
/// (DESIGN.md §5, GitHub #25 — the second half).
///
/// **What makes it safe.** Three things, and each one is load-bearing:
///
/// 1. **The destination lock is held across the read *and* the sweep.** The snapshot engine writes
///    objects before the manifest that references them, so between those two steps an object is on
///    disk and unreferenced. A prune that read the manifests before and swept after would delete
///    it. Reading under the same lock the writer takes removes the window rather than narrowing
///    it. A prune that cannot take the lock declines; so must a snapshot run (see "Not wired up"
///    below).
/// 2. **Every manifest is read before anything is deleted, and a manifest that will not parse
///    stops the prune outright.** The keep set has to be complete to be safe — an object is
///    deleted on the strength of an *absence* of references — so a reference set assembled from
///    "the manifests that happened to parse" is not a keep set, it is a guess.
/// 3. **The dropped manifests go before the objects.** Either order protects the retained
///    snapshots, but this one also means a prune interrupted half way never leaves a readable
///    manifest pointing at objects that are gone: the manifest is removed first, and what is left
///    behind is unreferenced objects, which the next prune collects. For the same reason, a
///    manifest that would *not* delete puts its references back into the keep set before the sweep
///    runs.
///
/// Retention itself is not re-decided here: `SnapshotRetention` owns the policy, this owns the
/// deleting.
///
/// **Not wired up yet.** `SnapshotEngine` does not take the destination lock, so point 1 only holds
/// against a second prune until it does: wrap the engine's object-and-manifest write in
/// `DestinationLock.acquire(purpose: .snapshot)` and have a run that cannot take it decline.
public struct ObjectPruner: Sendable {
    public struct Options: Sendable {
        public var policy: SnapshotRetentionPolicy
        /// Where a day and a week begin. UTC by default, matching the stamps in the file names:
        /// a destination has to thin the same way whichever Mac, and in whichever locale, last
        /// opened it (see `SnapshotRetention`).
        public var timeZone: TimeZone
        /// Objects to keep whatever the manifests say. The store is shared with `archives/`, which
        /// phase 3 has not built yet; when it does, its references come in here rather than being
        /// silently swept by a pruner that only knows about snapshots.
        public var alsoReferenced: Set<String>

        public init(
            policy: SnapshotRetentionPolicy = .standard,
            timeZone: TimeZone = .gmt,
            alsoReferenced: Set<String> = []
        ) {
            self.policy = policy
            self.timeZone = timeZone
            self.alsoReferenced = alsoReferenced
        }
    }

    public let destination: URL
    public var options: Options
    private let lock: DestinationLock

    public init(destination: URL, options: Options = Options(), lock: DestinationLock? = nil) {
        self.destination = destination
        self.options = options
        self.lock = lock ?? DestinationLock(destination: destination)
    }

    /// A dry run, for "pruning would free 2.3 GB" in Settings.
    ///
    /// It takes the lock too, so the answer is not assembled from a store being written into. The
    /// plan it returns must **not** then be handed to a delete loop: the lock is gone by the time
    /// this returns, and a snapshot taken in between would have its objects swept. `prune` plans
    /// again, inside its own lock, for exactly that reason.
    public func preview(now: Date = Date()) throws -> ObjectPrunePlan {
        let claim = try lock.acquire(purpose: .prune, now: now)
        defer { lock.release(claim) }
        return try analyse(now: now).plan
    }

    public func prune(now: Date = Date()) throws -> ObjectPruneReport {
        let claim = try lock.acquire(purpose: .prune, now: now)
        defer { lock.release(claim) }

        let fileManager = FileManager()
        let analysis = try analyse(now: now)
        var deletedManifests: [String] = []
        var failures: [String] = []
        var keep = analysis.plan.referencedObjects

        for dropped in analysis.plan.droppedSnapshots {
            let url = DestinationLayout.storeFolder(in: destination)
                .appendingPathComponent(dropped.relativePath)
            do {
                try fileManager.removeItem(at: url)
                deletedManifests.append(dropped.relativePath)
            } catch {
                // It is still restorable, so it still counts as a reference.
                failures.append(dropped.relativePath)
                keep.formUnion(analysis.referencesByDropped[dropped.relativePath] ?? [])
            }
        }

        let store = ObjectStore(destination: destination)
        var deletedObjects = 0
        var bytesReclaimed: Int64 = 0
        for sha256 in analysis.plan.unreferencedObjects where !keep.contains(sha256) {
            guard let url = try? store.objectFile(for: sha256) else { continue }
            let size = (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)??
                .int64Value ?? 0
            do {
                try store.remove(sha256: sha256)
                deletedObjects += 1
                bytesReclaimed += size
            } catch {
                failures.append(url.path)
            }
        }

        return ObjectPruneReport(
            plan: analysis.plan,
            manifestsDeleted: deletedManifests,
            objectsDeleted: deletedObjects,
            bytesReclaimed: bytesReclaimed,
            failures: failures)
    }

    // MARK: - Reading the destination

    /// The plan, plus the per-manifest references `prune` needs to put back when a manifest will
    /// not delete.
    struct Analysis {
        var plan: ObjectPrunePlan
        var referencesByDropped: [String: Set<String>]
    }

    private struct FoundManifest {
        var backupID: String
        var stamp: String
        var relativePath: String
        var manifest: SnapshotManifest

        var references: Set<String> {
            Set(manifest.entries.compactMap(\.sha256))
        }
    }

    func analyse(now: Date) throws -> Analysis {
        let fileManager = FileManager()
        guard ProjectLayout.isDirectory(destination, fileManager: fileManager) else {
            throw ObjectPruneError.destinationUnreachable(path: destination.path)
        }
        let snapshotsFolder = DestinationLayout.snapshotsFolder(in: destination)
        guard ProjectLayout.isDirectory(snapshotsFolder, fileManager: fileManager) else {
            // No `snapshots/` at all. A destination nothing has been backed up to yet, or one that
            // is only half there — a drive mounted without its contents, a cloud folder mid-sync.
            // Both read as "no references", and sweeping the store on that reading is unthinkable,
            // so this is a no-op rather than a mass delete.
            return Analysis(
                plan: ObjectPrunePlan(
                    manifestsRead: 0,
                    snapshotsKept: 0,
                    droppedSnapshots: [],
                    referencedObjects: options.alsoReferenced,
                    unreferencedObjects: [],
                    ignoredNames: []),
                referencesByDropped: [:])
        }

        var found: [String: [FoundManifest]] = [:]
        var ignored: [String] = []
        for backupID in try list(snapshotsFolder, fileManager: fileManager).sorted() {
            let folder = snapshotsFolder.appendingPathComponent(backupID, isDirectory: true)
            guard ProjectLayout.isDirectory(folder, fileManager: fileManager) else {
                ignored.append(backupID)
                continue
            }
            for name in try list(folder, fileManager: fileManager).sorted() {
                guard SnapshotManifestFile.isManifestFileName(name) else {
                    ignored.append("\(backupID)/\(name)")
                    continue
                }
                let url = folder.appendingPathComponent(name, isDirectory: false)
                let stamp = String(name.dropLast(SnapshotManifestFile.fileExtension.count + 1))
                guard let data = try? Data(contentsOf: url) else {
                    throw ObjectPruneError.manifestUnreadable(
                        path: url.path, underlying: "the file could not be read")
                }
                do {
                    found[backupID, default: []].append(
                        FoundManifest(
                            backupID: backupID,
                            stamp: stamp,
                            relativePath: SnapshotManifestFile.relativePath(
                                backupID: backupID, stamp: stamp),
                            manifest: try SnapshotManifestFile.decode(data)))
                } catch {
                    throw ObjectPruneError.manifestUnreadable(
                        path: url.path, underlying: String(describing: error))
                }
            }
        }

        // Retention is decided per project per destination, so one plan per `snapshots/<id>/`
        // folder. The folder is the grouping, not `manifest.backupID`: the folder is where the
        // layout promises a project's history lives, and a manifest that disagrees with the folder
        // it sits in must not be able to drag another project's snapshots into its plan.
        var kept = 0
        var dropped: [ObjectPrunePlan.DroppedSnapshot] = []
        var referenced = options.alsoReferenced
        var referencesByDropped: [String: Set<String>] = [:]
        var manifestsRead = 0

        for (backupID, manifests) in found {
            manifestsRead += manifests.count
            let byStamp = Dictionary(uniqueKeysWithValues: manifests.map { ($0.stamp, $0) })
            let plan = SnapshotRetention.plan(
                for: manifests.map { .init(id: $0.stamp, createdAt: $0.manifest.createdAt) },
                policy: options.policy,
                now: now,
                timeZone: options.timeZone)
            for decision in plan.decisions {
                guard let manifest = byStamp[decision.id] else { continue }
                if decision.keeps {
                    kept += 1
                    referenced.formUnion(manifest.references)
                } else {
                    dropped.append(
                        ObjectPrunePlan.DroppedSnapshot(
                            backupID: backupID,
                            relativePath: manifest.relativePath,
                            createdAt: decision.createdAt,
                            reason: decision.reason))
                    referencesByDropped[manifest.relativePath] = manifest.references
                }
            }
        }

        let unreferenced = try ObjectStore(destination: destination).allObjects()
            .subtracting(referenced)
            .sorted()

        return Analysis(
            plan: ObjectPrunePlan(
                manifestsRead: manifestsRead,
                snapshotsKept: kept,
                droppedSnapshots: dropped.sorted { $0.relativePath < $1.relativePath },
                referencedObjects: referenced,
                unreferencedObjects: unreferenced,
                ignoredNames: ignored),
            referencesByDropped: referencesByDropped)
    }

    /// Hidden files are *not* skipped: a `.tmp` sibling from an interrupted manifest write is
    /// hidden, and the point of this walk is to see it and deliberately ignore it.
    private func list(_ folder: URL, fileManager: FileManager) throws -> [String] {
        do {
            return try fileManager.contentsOfDirectory(atPath: folder.path)
        } catch {
            throw ObjectPruneError.snapshotsFolderUnreadable(path: folder.path)
        }
    }
}
