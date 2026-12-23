import Foundation

public enum SnapshotEngineError: Error, Equatable, Sendable {
    case destinationUnreachable(path: String)
    case destinationInsideProject(destination: String, project: String)
    case projectFolderMissing(path: String)
    case setNeverSettled(path: String)
    case manifestVerificationFailed(path: String)
}

/// What one backup run did, for the timeline in DESIGN.md §3.3.
public struct SnapshotOutcome: Sendable, Equatable {
    public enum Result: Sendable, Equatable {
        /// The file list matched the last snapshot, so nothing was written (DESIGN.md §5).
        case unchanged(matching: Int64)
        case written(snapshotID: Int64)
    }

    public var result: Result
    public var backupID: String
    public var fileCount: Int
    public var bytesTotal: Int64
    public var bytesAdded: Int64
    public var manifestPath: String

    public var wroteSomething: Bool {
        if case .written = result { return true }
        return false
    }
}

/// Progress for a long run. A first snapshot of a real library is many GB.
public struct SnapshotProgress: Sendable, Equatable {
    public var filesHashed: Int
    public var filesTotal: Int
    public var bytesWritten: Int64
    public var currentPath: String?
}

/// Takes one snapshot of one project to one destination (DESIGN.md §5).
///
/// The order matters and each step earns its place:
///
/// 1. **Settle** every set first. Live writes an `.als` in place, and a snapshot taken mid-save
///    stores a torn file that looks complete — the worst failure a backup tool has.
/// 2. **List, then hash**, serving hashes from the (path, size, mtime) cache so an unchanged
///    library is not re-read from end to end on every run.
/// 3. **Compare the content digest** with the last snapshot and stop if it matches, which is what
///    makes a daily run over 200 projects cheap.
/// 4. **Write objects, then the manifest.** In that order, so a manifest never references an
///    object that is not there yet — an interrupted run leaves unreferenced objects, which the
///    pruner collects, rather than a manifest that cannot be restored.
/// 5. **Verify** by reading the manifest back and checking it parses to what was written.
///
/// Nothing here writes to the project folder (principle 1): the project is opened read-only, and
/// `ProjectsAreReadOnlyTests` proves it.
public struct SnapshotEngine: Sendable {
    public struct Options: Sendable {
        public var lister: SnapshotFileLister
        public var settlePolicy: FileSettlePolicy
        /// Off by default (DESIGN.md §5: "Library samples are **not** copied unless…").
        public var copiesLibrarySamples: Bool

        public init(
            lister: SnapshotFileLister = SnapshotFileLister(),
            settlePolicy: FileSettlePolicy = FileSettlePolicy(),
            copiesLibrarySamples: Bool = false
        ) {
            self.lister = lister
            self.settlePolicy = settlePolicy
            self.copiesLibrarySamples = copiesLibrarySamples
        }
    }

    let database: ShelfDatabase
    public var options: Options

    public init(database: ShelfDatabase, options: Options = Options()) {
        self.database = database
        self.options = options
    }

    /// Runs one snapshot.
    ///
    /// `now` is a single instant used to stamp the manifest and the row, so one run is filed under
    /// one time. `clock` is separate and must actually advance — the settle loop measures a quiet
    /// period against it, so handing it `{ now }` would mean time never passes and the loop never
    /// ends. Tests inject a clock their sleeper moves forward.
    public func snapshot(
        projectFolder: URL,
        displayName: String,
        to destination: DestinationRecord,
        now: Date = Date(),
        observe: FileSettlePolicy.Observer = FileSettlePolicy.statFile,
        sleep: @escaping FileSettlePolicy.Sleeper = FileSettlePolicy.taskSleep,
        clock: @escaping FileSettlePolicy.Now = FileSettlePolicy.systemClock,
        progress: @Sendable (SnapshotProgress) -> Void = { _ in }
    ) async throws -> SnapshotOutcome {
        let fileManager = FileManager()
        let projectKey = PathKey.make(projectFolder)
        guard ProjectLayout.isDirectory(projectFolder, fileManager: fileManager) else {
            throw SnapshotEngineError.projectFolderMissing(path: projectKey)
        }

        let destinationURL = URL(fileURLWithPath: destination.path, isDirectory: true)
        guard ProjectLayout.isDirectory(destinationURL, fileManager: fileManager) else {
            throw SnapshotEngineError.destinationUnreachable(path: destination.path)
        }
        // Checked again here, not only when the destination was added: a folder can become a
        // library folder, or a project can be created above a destination, at any time.
        if PathKey.relativeComponents(of: PathKey.normalise(destination.path), under: projectKey) != nil {
            throw SnapshotEngineError.destinationInsideProject(
                destination: destination.path, project: projectKey)
        }

        let destinationID = try requireID(destination)
        let identity = try await database.snapshots.adoptIdentity(
            folderPath: projectKey, displayName: displayName, now: now)

        try await settleSets(in: projectFolder, observe: observe, sleep: sleep, clock: clock)
        try Task.checkCancellation()

        // The lister asks for a hash per file; the cache answers most of them.
        let entries = try options.lister.list(projectFolder: projectFolder)
        let hashed = try await hash(entries: entries, under: projectFolder, now: now, progress: progress)

        let manifest = SnapshotManifest(
            backupID: identity.backupID,
            projectPath: projectKey,
            displayName: displayName,
            createdAt: now,
            entries: hashed)
        let digest = manifest.contentDigest()

        if let last = try await database.snapshots.latestSnapshot(
            backupID: identity.backupID, destinationID: destinationID),
           last.contentDigest == digest {
            return SnapshotOutcome(
                result: .unchanged(matching: last.id ?? 0),
                backupID: identity.backupID,
                fileCount: manifest.fileEntries.count,
                bytesTotal: manifest.totalBytes,
                bytesAdded: 0,
                manifestPath: last.manifestPath)
        }

        let store = ObjectStore(destination: destinationURL)
        var bytesAdded: Int64 = 0
        var written = 0
        for entry in hashed where entry.kind == .file {
            try Task.checkCancellation()
            guard let sha = entry.sha256 else { continue }
            let source = projectFolder.appendingPathComponent(entry.path)
            let result = try store.put(contentsOf: source, expecting: sha)
            if result.wrote { bytesAdded += result.size }
            written += 1
            progress(SnapshotProgress(
                filesHashed: hashed.count,
                filesTotal: hashed.count,
                bytesWritten: bytesAdded,
                currentPath: entry.path))
        }

        let stamp = SnapshotManifestFile.stamp(for: now)
        let relativePath = SnapshotManifestFile.relativePath(
            backupID: identity.backupID, stamp: stamp)
        try writeManifest(manifest, relativePath: relativePath, in: destinationURL)
        try verifyManifest(relativePath: relativePath, in: destinationURL, expecting: digest)
        try writeProjectMarker(identity: identity, in: destinationURL)

        let record = try await database.snapshots.record(
            SnapshotRecord(
                backupID: identity.backupID,
                destinationID: destinationID,
                createdAt: now,
                manifestPath: relativePath,
                fileCount: manifest.fileEntries.count,
                bytesTotal: manifest.totalBytes,
                bytesAdded: bytesAdded,
                contentDigest: digest,
                verifiedAt: now))

        return SnapshotOutcome(
            result: .written(snapshotID: record.id ?? 0),
            backupID: identity.backupID,
            fileCount: manifest.fileEntries.count,
            bytesTotal: manifest.totalBytes,
            bytesAdded: bytesAdded,
            manifestPath: relativePath)
    }

    // MARK: - Steps

    /// DESIGN.md §5: "Never snapshot a set mid-save."
    private func settleSets(
        in projectFolder: URL,
        observe: FileSettlePolicy.Observer,
        sleep: @escaping FileSettlePolicy.Sleeper,
        clock: @escaping FileSettlePolicy.Now
    ) async throws {
        let fileManager = FileManager()
        guard let walker = fileManager.enumerator(
            at: projectFolder,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles])
        else { return }

        var sets: [URL] = []
        while let url = walker.nextObject() as? URL {
            if ProjectLayout.isSetFile(url) { sets.append(url) }
        }
        for set in sets.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            let verdict = try await options.settlePolicy.waitForSettle(
                set, observe: observe, sleep: sleep, now: clock)
            guard verdict.isSettled else {
                throw SnapshotEngineError.setNeverSettled(path: set.path)
            }
        }
    }

    /// Fills in each file entry's `sha256`, from the cache when size and mtime still match.
    private func hash(
        entries: [SnapshotManifest.Entry],
        under projectFolder: URL,
        now: Date,
        progress: @Sendable (SnapshotProgress) -> Void
    ) async throws -> [SnapshotManifest.Entry] {
        var filled: [SnapshotManifest.Entry] = []
        filled.reserveCapacity(entries.count)
        var index = 0
        for entry in entries {
            try Task.checkCancellation()
            index += 1
            guard entry.kind == .file else {
                filled.append(entry)
                continue
            }
            var copy = entry
            let url = projectFolder.appendingPathComponent(entry.path)
            let key = PathKey.make(url)
            if let size = entry.size, let mtime = entry.mtime,
               let cached = try await database.snapshots.cachedHash(
                path: key, size: size, mtime: mtime) {
                copy.sha256 = cached
            } else {
                let digest = try FileHash.sha256Hex(contentsOf: url)
                copy.sha256 = digest
                if let size = entry.size, let mtime = entry.mtime {
                    try await database.snapshots.cacheHash(
                        path: key, size: size, mtime: mtime, sha256: digest, now: now)
                }
            }
            filled.append(copy)
            progress(SnapshotProgress(
                filesHashed: index,
                filesTotal: entries.count,
                bytesWritten: 0,
                currentPath: entry.path))
        }
        return filled
    }

    private func writeManifest(
        _ manifest: SnapshotManifest,
        relativePath: String,
        in destination: URL
    ) throws {
        let fileManager = FileManager()
        let target = DestinationLayout.storeFolder(in: destination)
            .appendingPathComponent(relativePath)
        try fileManager.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try SnapshotManifestFile.encode(manifest)
        // Temp-then-rename, the same rule the object store follows: a half-written manifest must
        // never be readable as a complete one.
        let temporary = target.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: temporary)
        do {
            try fileManager.moveItem(at: temporary, to: target)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    /// Principle 4: read it back rather than assuming the write landed.
    private func verifyManifest(
        relativePath: String,
        in destination: URL,
        expecting digest: String
    ) throws {
        let target = DestinationLayout.storeFolder(in: destination)
            .appendingPathComponent(relativePath)
        guard let data = try? Data(contentsOf: target),
              let reread = try? SnapshotManifestFile.decode(data),
              reread.contentDigest() == digest
        else {
            throw SnapshotEngineError.manifestVerificationFailed(path: target.path)
        }
    }

    /// `snapshots/<backup-id>/project.json`, so a destination can be read on a Mac whose database
    /// knows nothing about it, and so a moved project can be re-adopted later (GitHub #23).
    ///
    /// Deliberately not named like a manifest, and `SnapshotManifestFile.isManifestFileName`
    /// rejects it, so the pruner walks past it.
    private func writeProjectMarker(identity: ProjectBackupIdentity, in destination: URL) throws {
        let folder = DestinationLayout.snapshotsFolder(in: destination)
            .appendingPathComponent(identity.backupID, isDirectory: true)
        try FileManager().createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try SnapshotManifestFile.encoder().encode(identity)
        try data.write(to: folder.appendingPathComponent("project.json"))
    }

    private func requireID(_ destination: DestinationRecord) throws -> Int64 {
        guard let id = destination.id else {
            throw SnapshotEngineError.destinationUnreachable(path: destination.path)
        }
        return id
    }
}
