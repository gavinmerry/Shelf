import Foundation

// MARK: - The zip seam

public enum ArchiveZipError: Error, Equatable, Sendable {
    case stagingFolderMissing(path: String)
    /// Something is already called `ARCHIVE.txt` in the staged copy. Nothing is overwritten
    /// (principle 3), and a second build over the first would also hash a manifest into itself.
    case manifestAlreadyPresent(path: String)
    /// The zip would be written inside the folder being zipped, so the archiver would be feeding
    /// itself.
    case zipFolderInsideStaging(zipFolder: String, staging: String)
    case zipAlreadyExists(path: String)
    case unreadable(path: String)
    /// The zip tool ran and failed. `message` is whatever it put on stderr, trimmed.
    case zipToolFailed(status: Int32, message: String)
    /// The tool reported success and there is no zip, or it is empty.
    case zipNotCreated(path: String)
}

extension ArchiveZipError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .stagingFolderMissing(let path):
            return "There is no staged archive copy at \(path)."
        case .manifestAlreadyPresent(let path):
            return "\(path) already exists, so this archive has been built once already."
        case .zipFolderInsideStaging(let zipFolder, let staging):
            return "The zip would be written to \(zipFolder), inside the folder being zipped (\(staging))."
        case .zipAlreadyExists(let path):
            return "There is already a file at \(path)."
        case .unreadable(let path):
            return "\(path) could not be read."
        case .zipToolFailed(let status, let message):
            return "The zip tool exited with \(status): \(message)."
        case .zipNotCreated(let path):
            return "No zip was written to \(path)."
        }
    }
}

/// A zip Shelf wrote, and the two facts every copy of it is checked against.
public struct ZipArchiveResult: Sendable, Equatable {
    public var zipFile: URL
    public var size: Int64
    public var sha256: String

    public init(zipFile: URL, size: Int64, sha256: String) {
        self.zipFile = zipFile
        self.size = size
        self.sha256 = sha256
    }
}

/// What came out of a zip. Also what a test-extraction counts.
public struct ZipExtraction: Sendable, Equatable {
    public var folder: URL
    public var fileCount: Int
    public var bytesExtracted: Int64
    /// The names at the root of the extraction, sorted. With `--keepParent` there is exactly one:
    /// the project folder. More than one means the archive would spray its contents into whatever
    /// folder the user extracted it in.
    public var topLevelEntries: [String]

    public init(folder: URL, fileCount: Int, bytesExtracted: Int64, topLevelEntries: [String]) {
        self.folder = folder
        self.fileCount = fileCount
        self.bytesExtracted = bytesExtracted
        self.topLevelEntries = topLevelEntries
    }
}

/// The read-back DESIGN.md §6.4 asks for: "re-read it, check the zip's checksum, and test-extract
/// it (or verify every entry's checksum)".
public struct ZipVerification: Sendable, Equatable {
    public var zipFile: URL
    public var fileCount: Int
    public var bytesExtracted: Int64
    public var topLevelEntries: [String]
    /// False when the zip could not be read back. Never a thrown error: a damaged copy on a
    /// destination is a state the row has to record, not something that aborts the run.
    public var isIntact: Bool
    /// Why it is not intact, in the house style (sentence case, no trailing full stop).
    public var message: String?

    public init(
        zipFile: URL,
        fileCount: Int = 0,
        bytesExtracted: Int64 = 0,
        topLevelEntries: [String] = [],
        isIntact: Bool,
        message: String? = nil
    ) {
        self.zipFile = zipFile
        self.fileCount = fileCount
        self.bytesExtracted = bytesExtracted
        self.topLevelEntries = topLevelEntries
        self.isIntact = isIntact
        self.message = message
    }
}

/// Writing and reading a zip, as an idea rather than as an implementation.
///
/// Foundation has no zip writer, and the one on this Mac is `ditto`, a Darwin process. `ShelfCore`
/// is portable (DESIGN.md §2), so it depends on this protocol and `ShelfPlatform` supplies
/// `DittoZipArchiver`. The seam is also what lets the copier's "a damaged copy never reaches
/// `verified`" rule be a real test instead of a hopeful comment: a fake archiver can say a zip is
/// broken without anybody having to break one.
public protocol ZipArchiving: Sendable {
    /// Writes `folder` into a new zip at `zipFile`, with the folder itself as the single top-level
    /// entry, and hashes what it wrote.
    func makeZip(of folder: URL, at zipFile: URL) throws -> ZipArchiveResult

    /// Extracts the whole zip into `folder`, which the call creates.
    @discardableResult
    func extract(_ zipFile: URL, into folder: URL) throws -> ZipExtraction

    /// Reads the zip back without keeping anything. `scratchRoot` is where a test-extraction may
    /// put its temporary tree; `nil` means the system temporary folder.
    func verify(_ zipFile: URL, scratchRoot: URL?) throws -> ZipVerification
}

extension ZipArchiving {
    /// The default read-back: extract the whole thing into a scratch folder, count it, delete it.
    ///
    /// Test-extraction rather than a cheaper per-entry CRC check, because §6.4 promises the archive
    /// "extracts" and because a CRC-only pass cannot notice a zip whose entries are fine and whose
    /// directory structure is not. It costs one full write and read of the archive's size, which is
    /// the price of finding out now rather than when the user needs it back.
    public func verify(_ zipFile: URL, scratchRoot: URL? = nil) throws -> ZipVerification {
        let fileManager = FileManager()
        let root = scratchRoot ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let folder = root.appendingPathComponent(
            "shelf-zip-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: folder) }

        do {
            let extraction = try extract(zipFile, into: folder)
            guard extraction.fileCount > 0 else {
                return ZipVerification(
                    zipFile: zipFile,
                    topLevelEntries: extraction.topLevelEntries,
                    isIntact: false,
                    message: "The zip extracted to nothing at all")
            }
            return ZipVerification(
                zipFile: zipFile,
                fileCount: extraction.fileCount,
                bytesExtracted: extraction.bytesExtracted,
                topLevelEntries: extraction.topLevelEntries,
                isIntact: true)
        } catch {
            return ZipVerification(
                zipFile: zipFile,
                isIntact: false,
                message: "The zip could not be extracted (\(String(describing: error)))")
        }
    }
}

/// Counts what is in a tree, for an extraction or a staged copy.
///
/// Shared because `ShelfPlatform`'s archiver has to report the same three numbers the default
/// verification does, and two walks would be two chances to count differently.
public enum ZipTreeSummary {
    public static func summarise(folder: URL) throws -> ZipExtraction {
        let fileManager = FileManager()
        var fileCount = 0
        var bytes: Int64 = 0
        var topLevel: [String] = []

        func walk(_ directory: URL, depth: Int) throws {
            let names: [String]
            do {
                names = try fileManager.contentsOfDirectory(
                    atPath: directory.path(percentEncoded: false))
            } catch {
                throw ArchiveZipError.unreadable(path: directory.path(percentEncoded: false))
            }
            for name in names.sorted() {
                if depth == 0 { topLevel.append(name) }
                let child = directory.appendingPathComponent(name)
                let attributes = try? fileManager.attributesOfItem(
                    atPath: child.path(percentEncoded: false))
                switch attributes?[.type] as? FileAttributeType {
                case .typeDirectory:
                    try walk(child, depth: depth + 1)
                case .typeRegular:
                    fileCount += 1
                    bytes += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
                default:
                    // A symlink is counted as an entry but not read: following it would measure
                    // whatever it points at, possibly the user's whole sample library.
                    fileCount += 1
                }
            }
        }

        try walk(folder, depth: 0)
        return ZipExtraction(
            folder: folder,
            fileCount: fileCount,
            bytesExtracted: bytes,
            topLevelEntries: topLevel.sorted())
    }
}

// MARK: - Building the archive

/// The zip, and the `ARCHIVE.txt` inside it.
public struct ArchiveBuildResult: Sendable, Equatable {
    public var zipFile: URL
    public var zipName: String
    public var size: Int64
    public var sha256: String
    /// The rendered manifest, so the caller can put it straight into `archive.archive_txt`.
    public var archiveText: String
    /// How many files `ARCHIVE.txt` lists — everything in the staged copy except itself.
    public var fileCount: Int
    public var manifestFile: URL
}

/// Turns a staged archive copy into `<Project> (archived YYYY-MM-DD).zip` (DESIGN.md §6.3).
///
/// It hashes every file in the staged copy, writes `ARCHIVE.txt` into the top of it, and hands the
/// folder to a `ZipArchiving`. Nothing here touches the original project: by this point
/// `ArchiveCollector` has already made the copy in Shelf's own staging area, which is the only
/// folder this writes into (principle 2).
///
/// `ARCHIVE.txt` is written *before* the zip and is not in its own file list, because a file cannot
/// contain its own hash. The text says so in as many words, so a reader who notices the absence is
/// not left wondering what else is missing.
public struct ArchiveBuilder: Sendable {
    public let zip: any ZipArchiving

    public init(zip: any ZipArchiving) {
        self.zip = zip
    }

    /// Hashes the staged copy, writes the manifest into it and zips it.
    ///
    /// `zipFolder` defaults to the staged copy's parent — the UUID folder `ArchiveCollector`
    /// created, which is Shelf's own. It may not be inside the staged copy itself.
    ///
    /// Reads and writes every byte of the project twice over, so run it off the main actor; throws
    /// `CancellationError` if the surrounding `Task` is cancelled.
    public func build(
        stagingFolder: URL,
        manifest: ArchiveManifest,
        zipFolder: URL? = nil
    ) throws -> ArchiveBuildResult {
        let fileManager = FileManager()
        guard ProjectLayout.isDirectory(stagingFolder, fileManager: fileManager) else {
            throw ArchiveZipError.stagingFolderMissing(path: PathKey.make(stagingFolder))
        }

        let zipRoot = zipFolder ?? stagingFolder.deletingLastPathComponent()
        let stagingKey = PathKey.make(stagingFolder)
        let zipRootKey = PathKey.make(zipRoot)
        if PathKey.relativeComponents(of: zipRootKey, under: stagingKey) != nil {
            throw ArchiveZipError.zipFolderInsideStaging(zipFolder: zipRootKey, staging: stagingKey)
        }

        let manifestFile = stagingFolder.appendingPathComponent(
            ArchiveManifestText.fileName, isDirectory: false)
        guard !fileManager.fileExists(atPath: manifestFile.path(percentEncoded: false)) else {
            throw ArchiveZipError.manifestAlreadyPresent(path: PathKey.make(manifestFile))
        }

        var completed = manifest
        completed.files = try digests(in: stagingFolder)
        let text = ArchiveManifestText.render(completed)
        // `withoutOverwriting` rather than a plain write: the existence check above is a courtesy
        // for the error message, this is the guarantee (principle 3).
        try Data(text.utf8).write(to: manifestFile, options: .withoutOverwriting)

        let zipName = completed.zipName
        let zipFile = zipRoot.appendingPathComponent(zipName, isDirectory: false)
        guard !fileManager.fileExists(atPath: zipFile.path(percentEncoded: false)) else {
            throw ArchiveZipError.zipAlreadyExists(path: PathKey.make(zipFile))
        }
        try fileManager.createDirectory(at: zipRoot, withIntermediateDirectories: true)

        let result = try zip.makeZip(of: stagingFolder, at: zipFile)
        return ArchiveBuildResult(
            zipFile: result.zipFile,
            zipName: zipName,
            size: result.size,
            sha256: result.sha256,
            archiveText: text,
            fileCount: completed.files.count,
            manifestFile: manifestFile)
    }

    /// A SHA-256 for every file in the staged copy, sorted by path (DESIGN.md §6.3).
    ///
    /// Directories and symlinks carry no bytes of their own, so they are not listed: a hash of a
    /// symlink would be a hash of whatever it points at, which is not in the archive.
    public func digests(in stagingFolder: URL) throws -> [ArchiveManifest.FileDigest] {
        let fileManager = FileManager()
        var digests: [ArchiveManifest.FileDigest] = []

        func walk(_ directory: URL, relative: String) throws {
            let names: [String]
            do {
                names = try fileManager.contentsOfDirectory(
                    atPath: directory.path(percentEncoded: false))
            } catch {
                throw ArchiveZipError.unreadable(path: PathKey.make(directory))
            }
            for name in names.sorted() {
                try Task.checkCancellation()
                let child = directory.appendingPathComponent(name)
                let path = relative.isEmpty
                    ? PathKey.normalise(name)
                    : "\(relative)/\(PathKey.normalise(name))"
                let attributes = try? fileManager.attributesOfItem(
                    atPath: child.path(percentEncoded: false))
                switch attributes?[.type] as? FileAttributeType {
                case .typeDirectory:
                    try walk(child, relative: path)
                case .typeRegular:
                    let hash: String
                    do {
                        hash = try FileHash.sha256Hex(contentsOf: child)
                    } catch {
                        throw ArchiveZipError.unreadable(path: PathKey.make(child))
                    }
                    digests.append(.init(
                        path: path,
                        size: (attributes?[.size] as? NSNumber)?.int64Value ?? 0,
                        sha256: hash))
                default:
                    continue
                }
            }
        }

        try walk(stagingFolder, relative: "")
        return digests.sorted { $0.path < $1.path }
    }
}

// MARK: - Copying it out

public enum ArchiveCopyError: Error, Equatable, Sendable {
    case destinationNotRecorded
    /// The folder is not there: an unplugged drive, an unmounted share, or a cloud folder the app
    /// that owns it has not recreated. Checked before the row moves, so a disconnected drive leaves
    /// nothing half-done.
    case destinationUnreachable(path: String)
    case sourceZipMissing(path: String)
    case archivesFolderNotCreated(path: String, underlying: String)
    /// No `archive_copy` row to work from — `recheck` was called for a destination this archive was
    /// never copied to.
    case noCopyRecorded(archiveID: Int64, destinationID: Int64)
}

extension ArchiveCopyError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .destinationNotRecorded:
            return "That destination has not been saved to the database yet."
        case .destinationUnreachable(let path):
            return "\(path) cannot be reached."
        case .sourceZipMissing(let path):
            return "There is no zip at \(path)."
        case .archivesFolderNotCreated(let path, let underlying):
            return "\(path) could not be created: \(underlying)."
        case .noCopyRecorded(let archiveID, let destinationID):
            return "Archive \(archiveID) has no copy on destination \(destinationID)."
        }
    }
}

/// What one destination's copy pass did (DESIGN.md §6.4).
public struct ArchiveCopyOutcome: Sendable, Equatable {
    public var copyID: Int64
    public var destinationID: Int64
    public var state: ArchiveCopyState
    /// Relative to the destination's `Shelf Backups/`.
    public var path: String
    public var bytesCopied: Int64
    /// True when the zip was already at the destination with the right checksum, so this pass
    /// verified rather than copied. A retry after a half-finished run lands here.
    public var alreadyPresent: Bool
    public var verification: ZipVerification?
    public var message: String?

    public var isVerified: Bool { state.isVerified }
}

/// Copies one archive's zip to one destination and proves it arrived (DESIGN.md §6.4).
///
/// The order is the whole design, and every step is a read-back rather than an assumption
/// (principle 4):
///
/// 1. **Check the destination before the row moves.** An unreachable folder throws, leaving no
///    `copying` row claiming work that never started.
/// 2. **Write to a temp name, then `moveItem`.** The same rule as `ObjectStore` and
///    `RestoreRunner`: the only call that puts the zip at its final path is one that physically
///    cannot overwrite anything (principle 3). A file already there with the archive's own checksum
///    is adopted — an interrupted run can be resumed — and a *different* file under that name is a
///    failure, never an overwrite.
/// 3. **Re-read and hash.** The copy is compared against `archive.sha256`, not against the local
///    zip: it is the recorded identity of the archive, and it is what the Archived screen shows.
/// 4. **Read it back as a zip**, through `ZipArchiving.verify` — a test-extraction by default. A
///    file whose bytes hash correctly is not yet an archive that opens.
///
/// ## "Syncing" is a different question from "online-only"
///
/// `OnlineOnlyScan.isOnlineOnly` in the app answers the **download** direction: a placeholder with
/// no local bytes. That is never true of a file Shelf has just finished writing, so it cannot be
/// reused here, and for a folder belonging to a File Provider extension there may be **no upload
/// signal at all** — nothing in the file system says "this has reached the server".
///
/// So the rule is stated and conservative rather than optimistic:
///
/// - A destination the user filed as **`cloud` never reaches `verified` on the pass that wrote
///   it.** It ends `syncing`, however healthy it looks, because the only thing Shelf can check is
///   that the bytes are complete *locally* (§6.4's own words: "best effort: check the file is
///   complete locally").
/// - It reaches `verified` only from a later, independent look — `recheck`, which is also §3.7's
///   "Re-check both copies now" — and only when the copy hashes correctly, reads back as a zip, and
///   has held its size and modification time still for a whole quiet period
///   (`Options.cloudSettlePolicy`).
///
/// That ordering is deliberate: DESIGN.md §6.5 moves the original project folder to the Bin once
/// every copy is verified, so "verified" has to mean a second opinion for the one kind of
/// destination whose write is not finished when the write returns.
public struct ArchiveCopier: Sendable {
    public struct Options: Sendable {
        /// How long a cloud destination's copy must hold its size and modification time before a
        /// re-check will call it verified. Longer than the snapshot engine's set-settling period,
        /// which only has to outlast one of Live's saves.
        public var cloudSettlePolicy: FileSettlePolicy
        /// Where a test-extraction may build its temporary tree. `nil` means the system temporary
        /// folder; a destination holding a 20 GB archive wants this pointed at a volume with room.
        public var scratchRoot: URL?

        public init(
            cloudSettlePolicy: FileSettlePolicy = FileSettlePolicy(
                quietPeriod: 10, timeout: 60, pollInterval: 1),
            scratchRoot: URL? = nil
        ) {
            self.cloudSettlePolicy = cloudSettlePolicy
            self.scratchRoot = scratchRoot
        }
    }

    /// Which look this is. The only thing it changes is whether a settled cloud copy may be called
    /// verified, which is exactly the rule above.
    private enum Pass {
        case firstCopy
        case recheck
    }

    let database: ShelfDatabase
    public let zip: any ZipArchiving
    public var options: Options
    /// Injected for the reason `ObjectStore`'s is: a closed write path gives a test no way to
    /// corrupt the bytes in flight, which would leave step 3 decoration that could be deleted with
    /// every test still green.
    private let copyBytes: ObjectStore.Copier

    public init(
        database: ShelfDatabase,
        zip: any ZipArchiving,
        options: Options = Options(),
        copyBytes: @escaping ObjectStore.Copier = ObjectStore.streamCopy
    ) {
        self.database = database
        self.zip = zip
        self.options = options
        self.copyBytes = copyBytes
    }

    public var store: ArchiveStore { ArchiveStore(database: database) }

    /// Where the zip goes on a destination: `Shelf Backups/archives/<zip name>`.
    public static func relativePath(ofZipNamed zipName: String) -> String {
        "\(DestinationLayout.archivesFolderName)/\(zipName)"
    }

    // MARK: - The copy pass

    /// Copies `zipFile` to `destination`, then reads it back.
    ///
    /// Hashes and extracts a whole archive, so run it off the main actor.
    @discardableResult
    public func copy(
        archive: ArchiveRecord,
        zipFile: URL,
        to destination: DestinationRecord,
        now: Date = Date(),
        observe: FileSettlePolicy.Observer = FileSettlePolicy.statFile,
        sleep: @escaping FileSettlePolicy.Sleeper = FileSettlePolicy.taskSleep,
        clock: @escaping FileSettlePolicy.Now = FileSettlePolicy.systemClock
    ) async throws -> ArchiveCopyOutcome {
        let fileManager = FileManager()
        guard let archiveID = archive.id else { throw ArchiveStoreError.archiveNotRecorded }
        guard let destinationID = destination.id else { throw ArchiveCopyError.destinationNotRecorded }
        guard fileManager.fileExists(atPath: zipFile.path(percentEncoded: false)) else {
            throw ArchiveCopyError.sourceZipMissing(path: PathKey.make(zipFile))
        }
        let destinationFolder = try reachableFolder(of: destination, fileManager: fileManager)

        let archivesFolder = DestinationLayout.archivesFolder(in: destinationFolder)
        do {
            try fileManager.createDirectory(at: archivesFolder, withIntermediateDirectories: true)
        } catch {
            throw ArchiveCopyError.archivesFolderNotCreated(
                path: PathKey.make(archivesFolder), underlying: String(describing: error))
        }

        let target = archivesFolder.appendingPathComponent(archive.zipName, isDirectory: false)
        let path = Self.relativePath(ofZipNamed: archive.zipName)
        let row = try await store.beginCopy(
            archiveID: archiveID, destinationID: destinationID, path: path, state: .copying)
        let copyID = try requireID(row)

        var bytesCopied: Int64 = 0
        var alreadyPresent = false
        if fileManager.fileExists(atPath: target.path(percentEncoded: false)) {
            // Already there. Adopt it only if it is this archive, byte for byte; otherwise stop,
            // because the one thing that must not happen is replacing somebody's zip.
            let landed = try? FileHash.sha256Hex(contentsOf: target)
            guard landed == archive.sha256 else {
                return try await fail(
                    copyID: copyID,
                    destinationID: destinationID,
                    path: path,
                    now: now,
                    message: "A different zip is already filed under that name at the destination")
            }
            alreadyPresent = true
        } else {
            do {
                bytesCopied = try write(zipFile, to: target, fileManager: fileManager)
            } catch {
                return try await fail(
                    copyID: copyID,
                    destinationID: destinationID,
                    path: path,
                    now: now,
                    message: "The zip could not be written to the destination "
                        + "(\(String(describing: error)))")
            }
        }

        return try await readBack(
            archive: archive,
            at: target,
            destination: destination,
            copyID: copyID,
            path: path,
            bytesCopied: bytesCopied,
            alreadyPresent: alreadyPresent,
            pass: .firstCopy,
            now: now,
            observe: observe,
            sleep: sleep,
            clock: clock)
    }

    // MARK: - Looking again

    /// Re-reads a copy that is already on a destination: DESIGN.md §3.7's "Re-check both copies
    /// now", and the only way a cloud copy reaches `verified`.
    @discardableResult
    public func recheck(
        archive: ArchiveRecord,
        on destination: DestinationRecord,
        now: Date = Date(),
        observe: FileSettlePolicy.Observer = FileSettlePolicy.statFile,
        sleep: @escaping FileSettlePolicy.Sleeper = FileSettlePolicy.taskSleep,
        clock: @escaping FileSettlePolicy.Now = FileSettlePolicy.systemClock
    ) async throws -> ArchiveCopyOutcome {
        let fileManager = FileManager()
        guard let archiveID = archive.id else { throw ArchiveStoreError.archiveNotRecorded }
        guard let destinationID = destination.id else { throw ArchiveCopyError.destinationNotRecorded }
        guard let row = try await store.copy(archiveID: archiveID, destinationID: destinationID) else {
            throw ArchiveCopyError.noCopyRecorded(archiveID: archiveID, destinationID: destinationID)
        }
        let destinationFolder = try reachableFolder(of: destination, fileManager: fileManager)
        let copyID = try requireID(row)
        let target = row.url(inDestinationAt: destinationFolder)

        guard fileManager.fileExists(atPath: target.path(percentEncoded: false)) else {
            return try await fail(
                copyID: copyID,
                destinationID: destinationID,
                path: row.path,
                now: now,
                message: "The copy is no longer at the destination")
        }

        return try await readBack(
            archive: archive,
            at: target,
            destination: destination,
            copyID: copyID,
            path: row.path,
            bytesCopied: 0,
            alreadyPresent: true,
            pass: .recheck,
            now: now,
            observe: observe,
            sleep: sleep,
            clock: clock)
    }

    // MARK: - Steps 3 and 4, shared by both passes

    private func readBack(
        archive: ArchiveRecord,
        at target: URL,
        destination: DestinationRecord,
        copyID: Int64,
        path: String,
        bytesCopied: Int64,
        alreadyPresent: Bool,
        pass: Pass,
        now: Date,
        observe: FileSettlePolicy.Observer,
        sleep: @escaping FileSettlePolicy.Sleeper,
        clock: @escaping FileSettlePolicy.Now
    ) async throws -> ArchiveCopyOutcome {
        let destinationID = try requireID(destination)

        let landed: String
        do {
            landed = try FileHash.sha256Hex(contentsOf: target)
        } catch {
            return try await fail(
                copyID: copyID, destinationID: destinationID, path: path, now: now,
                bytesCopied: bytesCopied, alreadyPresent: alreadyPresent,
                message: "The copy at the destination could not be read back")
        }
        guard landed == archive.sha256 else {
            return try await fail(
                copyID: copyID, destinationID: destinationID, path: path, now: now,
                bytesCopied: bytesCopied, alreadyPresent: alreadyPresent,
                message: "The copy at the destination hashes to \(landed.prefix(12)), not the "
                    + "\(archive.sha256.prefix(12)) this archive was recorded with")
        }

        let verification = try zip.verify(target, scratchRoot: options.scratchRoot)
        guard verification.isIntact else {
            return try await fail(
                copyID: copyID, destinationID: destinationID, path: path, now: now,
                bytesCopied: bytesCopied, alreadyPresent: alreadyPresent,
                verification: verification,
                message: verification.message ?? "The copy did not read back as a zip")
        }

        guard destination.kind == .cloud else {
            let row = try await store.setCopyState(.verified, id: copyID, now: now)
            return outcome(
                row: row, destinationID: destinationID, path: path, bytesCopied: bytesCopied,
                alreadyPresent: alreadyPresent, verification: verification)
        }

        // The cloud rule, stated in this type's documentation.
        let verdict = try await options.cloudSettlePolicy.waitForSettle(
            target, observe: observe, sleep: sleep, now: clock)
        switch verdict {
        case .vanished:
            return try await fail(
                copyID: copyID, destinationID: destinationID, path: path, now: now,
                bytesCopied: bytesCopied, alreadyPresent: alreadyPresent,
                verification: verification,
                message: "The copy disappeared from the sync folder while it was being checked")

        case .keepWaiting, .neverSettled:
            return try await settle(
                copyID: copyID, destinationID: destinationID, path: path, now: now,
                bytesCopied: bytesCopied, alreadyPresent: alreadyPresent,
                verification: verification,
                message: "The copy is still changing in the sync folder, so it may still be uploading")

        case .settled:
            switch pass {
            case .firstCopy:
                return try await settle(
                    copyID: copyID, destinationID: destinationID, path: path, now: now,
                    bytesCopied: bytesCopied, alreadyPresent: alreadyPresent,
                    verification: verification,
                    message: "Copied and checked on this Mac. A sync folder gives no sign of "
                        + "having finished uploading, so check it again before relying on it")
            case .recheck:
                let row = try await store.setCopyState(.verified, id: copyID, now: now)
                return outcome(
                    row: row, destinationID: destinationID, path: path, bytesCopied: bytesCopied,
                    alreadyPresent: alreadyPresent, verification: verification)
            }
        }
    }

    // MARK: - Recording a state

    private func fail(
        copyID: Int64,
        destinationID: Int64,
        path: String,
        now: Date,
        bytesCopied: Int64 = 0,
        alreadyPresent: Bool = false,
        verification: ZipVerification? = nil,
        message: String
    ) async throws -> ArchiveCopyOutcome {
        let row = try await store.setCopyState(.failed, id: copyID, message: message, now: now)
        return outcome(
            row: row, destinationID: destinationID, path: path, bytesCopied: bytesCopied,
            alreadyPresent: alreadyPresent, verification: verification)
    }

    private func settle(
        copyID: Int64,
        destinationID: Int64,
        path: String,
        now: Date,
        bytesCopied: Int64,
        alreadyPresent: Bool,
        verification: ZipVerification?,
        message: String
    ) async throws -> ArchiveCopyOutcome {
        let row = try await store.setCopyState(.syncing, id: copyID, message: message, now: now)
        return outcome(
            row: row, destinationID: destinationID, path: path, bytesCopied: bytesCopied,
            alreadyPresent: alreadyPresent, verification: verification)
    }

    private func outcome(
        row: ArchiveCopyRecord,
        destinationID: Int64,
        path: String,
        bytesCopied: Int64,
        alreadyPresent: Bool,
        verification: ZipVerification?
    ) -> ArchiveCopyOutcome {
        ArchiveCopyOutcome(
            copyID: row.id ?? 0,
            destinationID: destinationID,
            state: row.state,
            path: path,
            bytesCopied: bytesCopied,
            alreadyPresent: alreadyPresent,
            verification: verification,
            message: row.message)
    }

    // MARK: - Writing

    /// Streams the zip to a sibling temp name and renames it into place.
    ///
    /// `moveItem` has no overwriting form, so the final step cannot clobber a file that appeared
    /// while this one was copying — and the temp name is a sibling so the rename stays on the
    /// volume and is therefore atomic.
    private func write(_ source: URL, to target: URL, fileManager: FileManager) throws -> Int64 {
        let temporary = target.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).zip.tmp", isDirectory: false)
        do {
            let written = try copyBytes(source, temporary)
            try fileManager.moveItem(at: temporary, to: target)
            return written
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    private func reachableFolder(of destination: DestinationRecord, fileManager: FileManager) throws -> URL {
        let folder = URL(fileURLWithPath: destination.path, isDirectory: true)
        guard ProjectLayout.isDirectory(folder, fileManager: fileManager) else {
            throw ArchiveCopyError.destinationUnreachable(path: destination.path)
        }
        return folder
    }

    private func requireID(_ destination: DestinationRecord) throws -> Int64 {
        guard let id = destination.id else { throw ArchiveCopyError.destinationNotRecorded }
        return id
    }

    private func requireID(_ copy: ArchiveCopyRecord) throws -> Int64 {
        guard let id = copy.id else {
            throw ShelfStoreError.upsertReturnedNoRow(table: ArchiveCopyRecord.databaseTableName)
        }
        return id
    }
}
