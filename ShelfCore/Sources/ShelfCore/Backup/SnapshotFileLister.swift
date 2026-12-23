import Foundation

public enum SnapshotFileListerError: Error, Equatable, Sendable {
    /// A folder inside the project could not be read. Loud on purpose: a snapshot that silently
    /// omits a folder it could not open looks complete, restores incomplete, and takes the real
    /// copy's place under retention. Principle 4 — verify, don't assume.
    case unreadableDirectory(path: String, underlying: String)
    /// An item was listed by its parent directory but could not be stat'd a moment later, so its
    /// kind, size and mode are unknown.
    case unreadableItem(path: String, underlying: String)
}

/// Decides which files of one project folder go into a snapshot, as `SnapshotManifest.Entry`
/// values (DESIGN.md §5).
///
/// This is only the *list*. It reads no bytes of its own: hashing is injected, because the snapshot
/// engine keeps the "(path, size, mtime) → sha256" cache §5 asks for and must be able to answer
/// from it rather than re-hashing an 800 MB bounce that has not changed. The default closure does
/// hash the file, so a caller with no cache still gets a correct manifest.
///
/// Three things make this more than a file enumerator:
///
/// - **Directories are entries too**, including empty ones. `Ableton Project Info/` holds nothing
///   in the real project (`fixtures/README.md`) and it is exactly what makes a folder a project
///   under §4.1 — drop it and Shelf does not recognise what it restored.
/// - **Symlinks are recorded, never followed.** A restore writes the link back as a link; following
///   one would copy whatever it pointed at (possibly the user's whole sample library) into the
///   project, and a link that pointed outside the project would come back as a silent duplicate.
/// - **POSIX modes travel**, so a read-only tree restores read-only.
///
/// The walk is hand-written rather than built on `FileManager.enumerator(at:)` for two reasons:
/// `attributesOfItem(atPath:)` does not traverse symlinks (so a link is seen as a link, with its
/// own size and mtime), and a recursive walk can prune a folder *before* paying for its contents.
///
/// Deliberately loud: any directory it cannot read, or any hash the injected closure refuses,
/// aborts the listing. The engine owns the retry policy — §5 already says a project is left alone
/// until its files have been stable for a few seconds — and a half-list is worse than no list.
public struct SnapshotFileLister: Sendable {
    public typealias Hash = @Sendable (_ file: URL) throws -> String

    /// Hash a file's bytes. The default when no cache is supplied.
    public static let contentHash: Hash = { try FileHash.sha256Hex(contentsOf: $0) }

    public struct Options: Sendable, Equatable {
        /// Include Live's `Backup/` folder (`ProjectLayout.backupFolderName`).
        ///
        /// **Default on, unlike archives.** DESIGN.md §6 leaves `Backup/` out of an archive by
        /// default, and the two really do differ: an archive is the finished record of a project,
        /// where Live's rolling auto-saves are noise and cost zip space forever. A snapshot is the
        /// safety net, and those auto-saves are the only copy of a set as it was two hours ago —
        /// Live rotates them out on its own schedule, so once they are gone they exist nowhere.
        /// They are also tiny next to the audio, and content-addressing dedups the unchanged ones.
        public var includesLiveBackupFolder: Bool

        /// Skip names beginning with `.`, files and folders alike.
        ///
        /// On by default. This is principle 2 read from the other side: MAKID writes a `.MAKID/`
        /// folder into each project, and that is another app's bookkeeping, not the user's work —
        /// restoring it would reinstate a stale cache. Unknown dot-folders are ignored for the same
        /// reason, and dot-files are per-machine state (`.DS_Store`, `.localized`, editor droppings)
        /// that would otherwise make the content digest differ after merely opening a Finder window.
        public var skipsDotEntries: Bool

        /// Names skipped wherever they appear, whatever `skipsDotEntries` says.
        ///
        /// `.DS_Store` is listed explicitly even though the dot rule already covers it: Finder
        /// rewrites it whenever a window is resized, so leaving it in would make "has this project
        /// changed since the last backup?" answer yes for a project nobody touched.
        public var skippedFileNames: Set<String>

        /// Folder names never descended into and never listed.
        ///
        /// Always contains `DestinationLayout.storeFolderName` ("Shelf Backups"). `DestinationPolicy`
        /// refuses a destination inside a known project, but a folder can become a project after a
        /// destination is already in it, and the scanner prunes the name unconditionally for the
        /// same reason. Without this the first snapshot copies the object store into itself, and
        /// every snapshot after that copies the copy.
        public var prunedFolderNames: Set<String>

        public init(
            includesLiveBackupFolder: Bool = true,
            skipsDotEntries: Bool = true,
            skippedFileNames: Set<String> = [".DS_Store"],
            prunedFolderNames: Set<String> = [DestinationLayout.storeFolderName]
        ) {
            self.includesLiveBackupFolder = includesLiveBackupFolder
            self.skipsDotEntries = skipsDotEntries
            self.skippedFileNames = skippedFileNames
            self.prunedFolderNames = prunedFolderNames
        }
    }

    public var options: Options
    private let hash: Hash

    public init(
        options: Options = Options(),
        hash: @escaping Hash = SnapshotFileLister.contentHash
    ) {
        self.options = options
        self.hash = hash
    }

    /// The entries for one project folder, sorted by path.
    ///
    /// The sort is what makes `SnapshotManifest.contentDigest()` usable: the file system hands back
    /// directory entries in whatever order it likes, so two runs over an unchanged tree would
    /// otherwise digest differently and §5's "skip a project if its file list matches the last
    /// snapshot" would never skip anything.
    ///
    /// Paths are project-relative and `/`-separated, with no entry for the project folder itself.
    /// Throws `CancellationError` when the surrounding `Task` is cancelled — this walks a real
    /// tree, so run it off the main actor.
    public func list(projectFolder: URL) throws -> [SnapshotManifest.Entry] {
        try Task.checkCancellation()
        // `FileManager` is not `Sendable` and this package builds in Swift 6 language mode, so one
        // is made per call rather than stored — the same thing `ObjectStore` and `ProjectScanner` do.
        let fileManager = FileManager()
        var entries: [SnapshotManifest.Entry] = []
        try walk(
            folder: projectFolder,
            relative: "",
            into: &entries,
            fileManager: fileManager)
        entries.sort { $0.path < $1.path }
        return entries
    }

    private func walk(
        folder: URL,
        relative: String,
        into entries: inout [SnapshotManifest.Entry],
        fileManager: FileManager
    ) throws {
        let folderPath = folder.path(percentEncoded: false)
        let names: [String]
        do {
            names = try fileManager.contentsOfDirectory(atPath: folderPath)
        } catch {
            throw SnapshotFileListerError.unreadableDirectory(
                path: folderPath,
                underlying: String(describing: error))
        }

        for name in names {
            try Task.checkCancellation()
            if isSkipped(name: name) { continue }

            let child = folder.appendingPathComponent(name)
            let childPath = child.path(percentEncoded: false)
            // Live stores names as text while the file system hands them back in whatever Unicode
            // normalisation the volume uses, so every path that is compared or hashed is
            // precomposed first (`PathKey`).
            let path = relative.isEmpty
                ? PathKey.normalise(name)
                : "\(relative)/\(PathKey.normalise(name))"

            let attributes: [FileAttributeKey: Any]
            do {
                // lstat, not stat: a symlink reports itself here rather than its target.
                attributes = try fileManager.attributesOfItem(atPath: childPath)
            } catch {
                throw SnapshotFileListerError.unreadableItem(
                    path: childPath,
                    underlying: String(describing: error))
            }

            let size = (attributes[.size] as? NSNumber)?.int64Value
            let mtime = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970
            let mode = (attributes[.posixPermissions] as? NSNumber)
                .map { UInt16(truncatingIfNeeded: $0.uint32Value) & 0o7777 }

            switch attributes[.type] as? FileAttributeType {
            case .typeSymbolicLink:
                // No mode: macOS `chmod` follows a link, so a symlink's own permission bits are not
                // something a restore can reproduce or the user can have meant.
                entries.append(SnapshotManifest.Entry(
                    path: path,
                    kind: .symlink,
                    size: size,
                    mtime: mtime,
                    linkTarget: try fileManager.destinationOfSymbolicLink(atPath: childPath)))

            case .typeDirectory:
                if isPruned(folderName: name) { continue }
                // Listed before the recursion, so an empty folder still arrives and a restore
                // creates parents before their contents.
                entries.append(SnapshotManifest.Entry(
                    path: path,
                    kind: .directory,
                    mtime: mtime,
                    mode: mode))
                try walk(folder: child, relative: path, into: &entries, fileManager: fileManager)

            case .typeRegular:
                entries.append(SnapshotManifest.Entry(
                    path: path,
                    kind: .file,
                    sha256: try hash(child),
                    size: size,
                    mtime: mtime,
                    mode: mode))

            default:
                // A fifo, socket or device node. Not something a Live project contains, and
                // reading one could block for ever, so it is left out rather than hashed.
                continue
            }
        }
    }

    private func isSkipped(name: String) -> Bool {
        if options.skippedFileNames.contains(name) { return true }
        return options.skipsDotEntries && name.hasPrefix(".")
    }

    private func isPruned(folderName: String) -> Bool {
        if options.prunedFolderNames.contains(folderName) { return true }
        return !options.includesLiveBackupFolder && folderName == ProjectLayout.backupFolderName
    }
}
