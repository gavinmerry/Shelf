import Foundation

public enum RestoreError: Error, Equatable, Sendable {
    /// The folder the restore would be created *next to* is gone. Loud, because the alternative is
    /// inventing a location the user never chose.
    case parentFolderMissing(path: String)
    /// No `Shelf Backups/objects` at the destination: an unmounted drive, a cloud folder that has
    /// not synced, or a folder that was never a destination. Caught before anything is created, so
    /// a disconnected drive does not leave an empty restore folder behind.
    case destinationUnreachable(path: String)
    /// Every `<name> (restored 2 Nov) N` up to `RestoreRunner.maximumNameAttempts` was taken.
    case folderNamesExhausted(name: String, attempts: Int)
    /// The folder could not be created for a reason that is not "that name is taken" — a full or
    /// read-only volume, usually.
    case folderNotCreated(path: String, underlying: String)
}

/// A manifest path, checked before it is allowed anywhere near a `URL`.
///
/// This is the trap in GitHub #28. A manifest's relative path came off disk and is as trustworthy
/// as anything else that did. Splitting it into components is **not** by itself enough: a single
/// component can contain separators, so `["../../Library/Night Bus Home/x.als"]` sails past an
/// empty/`.`/`..` element check and `appendingPathComponent` walks straight out of the restore
/// folder. Both the whole-path and the already-split forms therefore come through here, and the
/// component rules are the same for both.
///
/// Components are precomposed the way `PathKey.normalise` does, because the manifest holds text and
/// the volume holds whatever normalisation it prefers; comparing the two unnormalised is how a
/// restored file ends up a duplicate of one that is already there.
public enum RestoreRelativePath {
    public enum Verdict: Equatable, Sendable {
        /// Safe to append one at a time, in order, to the restore folder.
        case safe([String])
        /// Carries the component as it was written, so a report can quote it.
        case unsafe(component: String)
    }

    /// Splits on `/` *without* dropping empty pieces, so `a//b`, `/a` and `a/` are rejected rather
    /// than quietly becoming `a/b`, `a` and `a`.
    public static func verdict(for path: String) -> Verdict {
        let pieces = path.precomposedStringWithCanonicalMapping
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        return verdict(forComponents: pieces)
    }

    public static func verdict(forComponents components: [String]) -> Verdict {
        guard !components.isEmpty else { return .unsafe(component: "") }
        var safe: [String] = []
        safe.reserveCapacity(components.count)
        for component in components {
            let normalised = component.precomposedStringWithCanonicalMapping
            guard !normalised.isEmpty, normalised != ".", normalised != "..",
                  !normalised.unicodeScalars.contains(where: isForbidden)
            else {
                return .unsafe(component: component)
            }
            safe.append(normalised)
        }
        return .safe(safe)
    }

    /// `/` escapes the folder, NUL truncates the path on the way to the file system, and `:` is
    /// shown as `/` by Finder and swapped for one by the older Carbon-era APIs.
    private static func isForbidden(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "/" || scalar == ":" || scalar.value == 0
    }
}

/// What a restore did, and what it could not do (DESIGN.md §5).
public struct RestoreReport: Sendable, Equatable {
    public enum SkipReason: Equatable, Sendable {
        case unsafePath(component: String)
        /// Pruned, or never written by an interrupted run.
        case objectMissing(sha256: String)
        /// The bytes in the store no longer hash to their name: bit rot, a truncated object, or a
        /// cloud folder that has a placeholder where the file should be (principle 4).
        case objectFailedVerification(sha256: String)
        /// The object came out of the store intact and the bytes that landed in the restore folder
        /// are not those bytes: a volume that accepted a write and lost it, or a short write to a
        /// nearly full disk. Only ever reported when `verifyWritten` is on (GitHub #42).
        case writtenBytesFailedVerification(sha256: String)
        case noContentHash
        case noLinkTarget
        /// A folder on the way to this entry could not be created, or something is already there
        /// that this run did not put there.
        case parentFolderUnavailable(path: String)
        /// The manifest lists the same path twice.
        case alreadyRestored
        case writeFailed(String)

        /// Sentence case, no trailing full stop: the house style for the warnings in
        /// `design/source`. The path is the report entry's, so it is not repeated here.
        public var message: String {
            switch self {
            case .unsafePath(let component):
                "The backup records that file under a name Shelf will not write (\(component))"
            case .objectMissing:
                "The backed-up copy of that file is no longer in the destination"
            case .objectFailedVerification:
                "The backed-up copy of that file did not match its checksum"
            case .writtenBytesFailedVerification:
                "The restored copy of that file did not match its checksum, so it was not kept"
            case .noContentHash:
                "The backup has no checksum for that file"
            case .noLinkTarget:
                "The backup does not say where that alias pointed"
            case .parentFolderUnavailable(let path):
                "The folder \(path) could not be created"
            case .alreadyRestored:
                "The backup lists that path twice"
            case .writeFailed(let reason):
                "That file could not be written (\(reason))"
            }
        }
    }

    public struct Skipped: Sendable, Equatable {
        public var path: String
        public var kind: SnapshotManifest.EntryKind
        public var reason: SkipReason

        public init(path: String, kind: SnapshotManifest.EntryKind, reason: SkipReason) {
            self.path = path
            self.kind = kind
            self.reason = reason
        }
    }

    /// The folder that was created. It did not exist before this run.
    public var folder: URL
    public var filesRestored: Int
    public var directoriesRestored: Int
    public var symlinksRestored: Int
    public var bytesRestored: Int64
    /// In manifest order, each naming the file and why it is not there.
    public var skipped: [Skipped]
    /// Whether this run re-read what it wrote at all (`RestoreRunner.VerifyWritten`, GitHub #42).
    ///
    /// Recorded separately from `verifiedPaths` because an empty list is ambiguous on its own: a
    /// run that verified nothing and a run that restored nothing look identical, and "complete" has
    /// to mean the same thing every time it is shown.
    public var verifiedWrittenBytes: Bool
    /// Files whose bytes were read back and checked against the manifest's checksum before they
    /// were allowed into the restore folder, in manifest order. Empty when verification was off.
    public var verifiedPaths: [String]

    public var folderName: String { folder.lastPathComponent }

    /// False when the folder is a partial copy of the project. The UI needs this to say "restored,
    /// with 3 files missing" rather than "restored".
    public var isComplete: Bool { skipped.isEmpty }
}

/// Progress for a long restore: a project is often several GB.
public struct RestoreProgress: Sendable, Equatable {
    public var entriesDone: Int
    public var entriesTotal: Int
    public var bytesRestored: Int64
    public var currentPath: String?
}

/// Rebuilds one snapshot into a **new** folder next to the original (DESIGN.md §5, principle 3).
///
/// Overwriting is an absent capability here, not a check:
///
/// - The folder is created with `withIntermediateDirectories: false` and the restore *learns* that
///   a name is taken from the failure, then tries the next name. Asking first and creating second
///   is a race whose loser silently writes into somebody else's folder.
/// - Every directory inside is created the same way, and every file arrives by `moveItem`, which
///   has no overwriting form at all. The bytes are streamed to a sibling temp name first — the same
///   temp-then-rename rule the object store and the manifest writer follow — so the only call that
///   puts a file at its final path is one that cannot overwrite anything.
///
/// Two consequences of trusting nothing in the manifest:
///
/// - **Every path is checked by `RestoreRelativePath`** before it becomes a `URL`.
/// - **Only directories this run created are written into.** A manifest that lists a symlink
///   `Samples -> /Users/x/Music` and then a file `Samples/take.wav` would otherwise have the second
///   write follow the first out of the restore folder; `createDirectory` finding something already
///   there is exactly the signal that makes that entry a skip. This is why the run tracks the
///   folders it made instead of asking the file system whether a parent exists.
///
/// **What is verified, and when.** `ObjectStore.copyOut` always proves the object in the store
/// hashes to its name. Whether the bytes that *landed* are read back as well is `verifyWritten`:
/// on by default below a size, because the check costs a third pass over the project
/// (GitHub #42). `RestoreReport.verifiedWrittenBytes` and `verifiedPaths` say which files a run
/// actually checked, so "complete" does not quietly mean two different things.
///
/// **A partial restore proceeds.** An object that fails its hash, or that pruning removed, is named
/// in the report and the run carries on. Aborting would throw away the 95% that is intact, which is
/// the opposite of what somebody restoring a lost project wants, and nothing is overwritten, so a
/// partial folder costs only disk space and can simply be deleted. `RestoreReport.isComplete` says
/// which of the two happened; only the failures in `RestoreError` — no folder, no destination —
/// stop a run, because then there is nothing to carry on with.
public struct RestoreRunner: Sendable {
    /// Whether a restore reads back what it wrote before it counts it (GitHub #42).
    ///
    /// `ObjectStore.copyOut` verifies the object *in the store*, which catches bit rot and a
    /// half-synced cloud file. It does not catch a volume that accepts a write and loses it, or a
    /// short write to a nearly full disk — and the one moment a user relies on a backup is the one
    /// moment that would bite, with the report saying the restore succeeded.
    ///
    /// It is an option rather than a rule because the check reads the project a third time (once
    /// out of the store, once back in), which is real money on a multi-GB project. The size is the
    /// whole restore's, decided once from the manifest, so every file in a run is treated the same
    /// way and `RestoreReport.verifiedWrittenBytes` means something.
    public enum VerifyWritten: Sendable, Equatable {
        case always
        case never
        /// Verify when the manifest's files add up to no more than this many bytes.
        case underTotalSize(Int64)

        /// 4 GB: a Live project that fits comfortably inside it is cheap to read twice, and one
        /// that does not is a project where the extra pass is minutes rather than seconds.
        public static let standard = VerifyWritten.underTotalSize(4_000_000_000)

        func applies(toTotalBytes bytes: Int64) -> Bool {
            switch self {
            case .always: true
            case .never: false
            case .underTotalSize(let limit): bytes <= limit
            }
        }
    }

    /// `<name> (restored 2 Nov)` through `… 99`. Past that, something is wrong that another folder
    /// will not fix.
    public static let maximumNameAttempts = 99

    public let store: ObjectStore
    public let verifyWritten: VerifyWritten

    public init(store: ObjectStore, verifyWritten: VerifyWritten = .standard) {
        self.store = store
        self.verifyWritten = verifyWritten
    }

    /// Restores `manifest` into a new folder inside `parentFolder`.
    ///
    /// `parentFolder` is passed in rather than derived from `manifest.projectPath`: the project may
    /// have been moved or deleted (that is usually why somebody is restoring), and the user may be
    /// restoring somewhere else entirely. The caller picks; §5's "next to the original" is the
    /// app's default, not a rule this type can enforce.
    ///
    /// `now` stamps the folder name. `displayName` overrides the manifest's, for restoring a
    /// project that has since been renamed.
    ///
    /// Throws `CancellationError` when the surrounding `Task` is cancelled; this copies real files,
    /// so run it off the main actor.
    @discardableResult
    public func restore(
        _ manifest: SnapshotManifest,
        into parentFolder: URL,
        displayName: String? = nil,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        progress: @Sendable (RestoreProgress) -> Void = { _ in }
    ) throws -> RestoreReport {
        // `FileManager` is not `Sendable` and this package builds in Swift 6 language mode, so one
        // is made per call rather than stored — as `ObjectStore` and `SnapshotFileLister` do.
        let fileManager = FileManager()
        guard ProjectLayout.isDirectory(parentFolder, fileManager: fileManager) else {
            throw RestoreError.parentFolderMissing(path: PathKey.make(parentFolder))
        }
        guard ProjectLayout.isDirectory(store.objectsFolder, fileManager: fileManager) else {
            throw RestoreError.destinationUnreachable(path: PathKey.make(store.destination))
        }

        let folder = try makeRestoreFolder(
            displayName: displayName ?? manifest.displayName,
            now: now,
            timeZone: timeZone,
            in: parentFolder,
            fileManager: fileManager)
        let folderKey = PathKey.make(folder)

        // Decided once, before anything is written, from what the manifest says the restore weighs.
        let verifies = verifyWritten.applies(
            toTotalBytes: manifest.entries.reduce(0) { $0 + ($1.kind == .file ? ($1.size ?? 0) : 0) })

        var report = RestoreReport(
            folder: folder,
            filesRestored: 0,
            directoriesRestored: 0,
            symlinksRestored: 0,
            bytesRestored: 0,
            skipped: [],
            verifiedWrittenBytes: verifies,
            verifiedPaths: [])

        // Sorted, so a parent is always created before anything inside it. Lexicographic order on
        // `/`-separated paths does that for free: `Samples` sorts before `Samples/take.wav`.
        let entries = manifest.entries.sorted { $0.path < $1.path }
        var createdFolders: Set<String> = [""]
        var writtenPaths: Set<String> = []
        /// Directory entries, held back for the metadata pass. A folder's own mode and date can
        /// only be set once nothing more is going to be written into it.
        var restoredFolders: [(key: String, entry: SnapshotManifest.Entry)] = []

        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            defer {
                progress(RestoreProgress(
                    entriesDone: index + 1,
                    entriesTotal: entries.count,
                    bytesRestored: report.bytesRestored,
                    currentPath: entry.path))
            }

            let components: [String]
            switch RestoreRelativePath.verdict(for: entry.path) {
            case .safe(let checked):
                components = checked
            case .unsafe(let component):
                report.skipped.append(.init(
                    path: entry.path, kind: entry.kind, reason: .unsafePath(component: component)))
                continue
            }

            let key = components.joined(separator: "/")
            guard !writtenPaths.contains(key) else {
                report.skipped.append(.init(path: entry.path, kind: entry.kind, reason: .alreadyRestored))
                continue
            }
            let target = components.reduce(folder) {
                $0.appendingPathComponent($1, isDirectory: entry.kind == .directory)
            }
            // Belt and braces after the component rules: if anything ever gets past them, it still
            // does not leave the folder. Same path arithmetic `DestinationPolicy` uses, rather than
            // a hand-rolled prefix test — `path(percentEncoded:)` keeps the trailing slash on a
            // directory URL, so comparing those raw is a bug waiting to happen.
            guard let inside = PathKey.relativeComponents(of: PathKey.make(target), under: folderKey),
                  !inside.isEmpty
            else {
                report.skipped.append(.init(
                    path: entry.path, kind: entry.kind, reason: .unsafePath(component: entry.path)))
                continue
            }

            let folderComponents = entry.kind == .directory ? components : Array(components.dropLast())
            do {
                try makeFolders(
                    folderComponents,
                    under: folder,
                    created: &createdFolders,
                    fileManager: fileManager)
            } catch {
                report.skipped.append(.init(
                    path: entry.path,
                    kind: entry.kind,
                    reason: .parentFolderUnavailable(path: folderComponents.joined(separator: "/"))))
                continue
            }

            switch entry.kind {
            case .directory:
                writtenPaths.insert(key)
                restoredFolders.append((key, entry))
                report.directoriesRestored += 1

            case .file:
                guard let sha256 = entry.sha256 else {
                    report.skipped.append(.init(
                        path: entry.path, kind: entry.kind, reason: .noContentHash))
                    continue
                }
                do {
                    try write(
                        sha256: sha256, to: target, verifying: verifies, fileManager: fileManager)
                } catch {
                    report.skipped.append(.init(
                        path: entry.path, kind: entry.kind, reason: Self.reason(for: error)))
                    continue
                }
                apply(entry, to: target, fileManager: fileManager)
                writtenPaths.insert(key)
                report.filesRestored += 1
                report.bytesRestored += entry.size ?? 0
                if verifies { report.verifiedPaths.append(entry.path) }

            case .symlink:
                guard let linkTarget = entry.linkTarget, !linkTarget.isEmpty else {
                    report.skipped.append(.init(
                        path: entry.path, kind: entry.kind, reason: .noLinkTarget))
                    continue
                }
                do {
                    // The path form, not `createSymbolicLink(at:withDestinationURL:)`: the recorded
                    // target is written back verbatim, so a relative link stays relative and is
                    // never resolved against anything here. `createSymbolicLink` fails rather than
                    // replacing an existing item, which is the rule this whole type is built on.
                    //
                    // No mode or date follows: `chmod` and `utimes` both follow a link on macOS, so
                    // setting either here would quietly rewrite the *target* — which is why the
                    // lister records neither for a symlink in the first place.
                    try fileManager.createSymbolicLink(
                        atPath: PathKey.normalise(target.path(percentEncoded: false)),
                        withDestinationPath: linkTarget)
                } catch {
                    report.skipped.append(.init(
                        path: entry.path, kind: entry.kind, reason: Self.reason(for: error)))
                    continue
                }
                writtenPaths.insert(key)
                report.symlinksRestored += 1
            }
        }

        // Deepest first. A folder restored as `r-xr-xr-x` is still traversable, but one restored
        // read-only without execute is not, and its children would then be unreachable — so every
        // child's metadata is set while its parents are still the default mode.
        for folderEntry in restoredFolders.sorted(by: { $0.key > $1.key }) {
            let url = folderEntry.key.split(separator: "/").reduce(folder) {
                $0.appendingPathComponent(String($1), isDirectory: true)
            }
            apply(folderEntry.entry, to: url, fileManager: fileManager)
        }

        return report
    }

    // MARK: - The folder

    /// Tries `<name> (restored 2 Nov)`, then `… 2`, `… 3`, taking the first name the file system
    /// lets it create. Nothing asks whether a name is free: "already there" arrives as
    /// `NSFileWriteFileExistsError`, and any other failure stops the run instead of being retried
    /// 99 times under a different name.
    private func makeRestoreFolder(
        displayName: String,
        now: Date,
        timeZone: TimeZone,
        in parentFolder: URL,
        fileManager: FileManager
    ) throws -> URL {
        var name = ""
        for attempt in 1...Self.maximumNameAttempts {
            name = RestoreFolderName.make(
                displayName: displayName, restoredOn: now, timeZone: timeZone, attempt: attempt)
            let candidate = parentFolder.appendingPathComponent(name, isDirectory: true)
            do {
                try fileManager.createDirectory(at: candidate, withIntermediateDirectories: false)
                return candidate
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                && error.code == NSFileWriteFileExistsError {
                continue
            } catch {
                throw RestoreError.folderNotCreated(
                    path: PathKey.make(candidate),
                    underlying: String(describing: error))
            }
        }
        throw RestoreError.folderNamesExhausted(name: name, attempts: Self.maximumNameAttempts)
    }

    /// Creates any folder in `components` this run has not already created, recording each.
    ///
    /// Throwing on an item that is already there is the point, not an inconvenience: the only
    /// things inside the restore folder are the ones this run put there, so anything in the way is
    /// a file or a symlink an earlier manifest entry planted, and writing through it is how a
    /// crafted manifest would reach outside the folder.
    private func makeFolders(
        _ components: [String],
        under root: URL,
        created: inout Set<String>,
        fileManager: FileManager
    ) throws {
        var url = root
        var key = ""
        for component in components {
            url = url.appendingPathComponent(component, isDirectory: true)
            key = key.isEmpty ? component : "\(key)/\(component)"
            if created.contains(key) { continue }
            try fileManager.createDirectory(at: url, withIntermediateDirectories: false)
            created.insert(key)
        }
    }

    // MARK: - One file

    /// Streams an object out of the store to a sibling temp name, verifying it on the way
    /// (`ObjectStore.copyOut`, principle 4), then moves it into place.
    ///
    /// The split matters. `copyOut` writes over whatever is at the path it is given, so it is only
    /// ever given a name this run invented a moment ago, inside a folder this run created; the step
    /// that puts the file where the manifest says is `moveItem`, which fails rather than replacing.
    /// A failed verification therefore leaves a temp file to delete and no file at the real path.
    ///
    /// `copyOut` checks the object *in the store*, before it is copied. With `verifying` on, the
    /// bytes that came out are hashed too — the restore's half of principle 4, and the only check
    /// that the volume which accepted the write actually kept it (GitHub #42).
    ///
    /// The check happens before the rename, exactly as `ObjectStore.put` does it on the way in.
    /// That is deliberate: the temp file is a sibling of the real path, so the `moveItem` that
    /// follows is a rename within the volume and moves no bytes, and a failure therefore leaves a
    /// temp file to delete rather than a file in the restore folder that is quietly wrong.
    private func write(
        sha256: String,
        to target: URL,
        verifying: Bool,
        fileManager: FileManager
    ) throws {
        let temporary = target.deletingLastPathComponent()
            .appendingPathComponent(".shelf-restore-\(UUID().uuidString).tmp", isDirectory: false)
        do {
            try store.copyOut(sha256: sha256, to: temporary)
            if verifying {
                let landed = try FileHash.sha256Hex(contentsOf: temporary)
                guard landed == sha256 else {
                    throw RestoreWriteError.writtenBytesFailedVerification(
                        sha256: sha256, actual: landed)
                }
            }
            try fileManager.moveItem(at: temporary, to: target)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    /// Puts the recorded modification date and POSIX mode back (DESIGN.md §5: a read-only project
    /// tree restores read-only).
    ///
    /// Date before mode, so a file that is about to become `r--r--r--` is still writable when its
    /// date is set. Failures are ignored on purpose: the realistic cause is a volume that cannot
    /// represent a POSIX mode at all — exFAT, or a share mounted over SMB — and refusing to restore
    /// a project onto the user's external drive because its file system has no permission bits
    /// would be absurd. The bytes are what was verified; this is the dressing.
    private func apply(_ entry: SnapshotManifest.Entry, to url: URL, fileManager: FileManager) {
        // Normalised, so a directory URL's trailing slash never reaches `chmod`.
        let path = PathKey.normalise(url.path(percentEncoded: false))
        if let mtime = entry.mtime {
            try? fileManager.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: mtime)], ofItemAtPath: path)
        }
        if let mode = entry.mode {
            try? fileManager.setAttributes(
                [.posixPermissions: NSNumber(value: mode & 0o7777)], ofItemAtPath: path)
        }
    }

    private static func reason(for error: Error) -> RestoreReport.SkipReason {
        switch error {
        case ObjectStoreError.objectMissing(let sha256):
            return .objectMissing(sha256: sha256)
        case ObjectStoreError.verificationFailed(let expected, _):
            return .objectFailedVerification(sha256: expected)
        case RestoreWriteError.writtenBytesFailedVerification(let sha256, _):
            return .writtenBytesFailedVerification(sha256: sha256)
        default:
            return .writeFailed(String(describing: error))
        }
    }
}

/// Thrown only inside `RestoreRunner.write`, and only with `verifyWritten` on.
///
/// Not a `RestoreError`: those are the three failures that stop a whole run, and this one skips a
/// file and carries on like every other per-file failure. `actual` is carried so a log can say what
/// the bytes hashed to instead.
enum RestoreWriteError: Error, Equatable, Sendable {
    case writtenBytesFailedVerification(sha256: String, actual: String)
}
