import Foundation
import GRDB

/// Step 5 of the archive wizard: what happens to the original folder, and what stays on this Mac
/// (DESIGN.md §6.5, GitHub #35).
///
/// Everything here is a decision, never an action. The two actions step 5 performs are both
/// unavailable to this target by design — moving a folder to the Bin is `FileManager.trashItem`,
/// which only exists on Darwin, and encoding a listening copy is AVFoundation — so they live in
/// `ShelfPlatform` or the app and are driven by the values below. The decisions are the part with
/// the interesting mistakes in it: "one destination is still syncing" has to block a move that
/// cannot be undone, and that is a unit test over `archive_copy` states rather than something
/// anybody finds out by archiving a real project.
public enum ArchiveAfterwards {}

// MARK: - The copies, as step 5 sees them

extension ArchiveAfterwards {
    /// The `archive_copy.state` vocabulary of DESIGN.md §6.4, as a value step 5 can reason about.
    ///
    /// Deliberately a `String` raw value matching the column exactly, so the row and this enum
    /// cannot drift apart, and so a state this build does not know about is a failed conversion
    /// rather than a silent `verified`.
    public enum CopyState: String, Sendable, Equatable, Hashable, CaseIterable {
        case pending
        case copying
        /// The zip is complete and checksummed on this Mac, but the folder it sits in has not
        /// finished uploading. §6.4 calls this best effort for a reason: Shelf can see the local
        /// file and nothing else (principle 6, no vendor APIs).
        case syncing
        case verified
        case failed

        /// The only state §6.5 accepts before the original folder may be moved.
        public var isVerified: Bool { self == .verified }

        /// The bytes are whole and hashed *here*. True for `syncing` as well as `verified`, and it
        /// is the whole basis of the manual override below: a `syncing` copy has already been read
        /// back and checked, and what remains unknown is a transfer Shelf is not allowed to watch.
        public var hasLandedLocally: Bool { self == .syncing || self == .verified }

        /// The badge on the Archived list (DESIGN.md §3.6).
        public var label: String {
            switch self {
            case .pending: "Waiting"
            case .copying: "Copying"
            case .syncing: "Syncing"
            case .verified: "Verified"
            case .failed: "Failed"
            }
        }
    }

    /// One destination's copy of one archive, named the way the user would recognise it.
    public struct CopyStatus: Sendable, Equatable, Identifiable {
        public var destinationID: Int64
        /// The destination's name, so a blocker can say "still syncing to Studio Cloud" rather
        /// than quoting a row id at somebody.
        public var destinationName: String
        public var kind: DestinationKind
        public var state: CopyState
        public var verifiedAt: Date?
        /// `archive_copy.message`: why a copy failed, as recorded by step 4.
        public var message: String?

        public var id: Int64 { destinationID }

        public init(
            destinationID: Int64,
            destinationName: String,
            kind: DestinationKind,
            state: CopyState,
            verifiedAt: Date? = nil,
            message: String? = nil
        ) {
            self.destinationID = destinationID
            self.destinationName = destinationName
            self.kind = kind
            self.state = state
            self.verifiedAt = verifiedAt
            self.message = message
        }
    }
}

// MARK: - Bin or keep

extension ArchiveAfterwards {
    /// DESIGN.md §6.5's first sentence: "Either move the original project folder to the Bin once
    /// all copies are verified, or keep it." The user's answer, taken in the wizard.
    public enum OriginalChoice: String, Sendable, Equatable, CaseIterable {
        case moveToBin
        case keep

        /// The radio buttons in step 5.
        public var label: String {
            switch self {
            case .moveToBin: "Move the original to the Bin"
            case .keep: "Keep the original where it is"
            }
        }
    }

    /// The user's answer to a wait that may never end — see `binVerdict` for why one exists at all.
    public enum BinOverride: Sendable, Equatable {
        case none
        /// "I accept the copies that are still syncing." Carries the moment it was given so the
        /// app can record who decided what, and so nothing here reads a clock.
        case userAcceptedSyncingCopies(at: Date)
    }

    /// Whether the original folder may go to the Bin, and if not, what is holding it up.
    public enum BinVerdict: Sendable, Equatable {
        /// The user chose to keep the original. Nothing is moved, whatever the copies say.
        case keepingOriginal
        /// Every copy verified (or the user overrode a syncing one). The folder may be moved.
        case move
        /// At least one copy has not verified yet. Carried in the order the destinations were
        /// given, so the UI lists them the way the cards are stacked.
        case waiting(blockers: [CopyStatus])
        /// A copy failed outright. Kept apart from `waiting` because waiting resolves itself and
        /// this does not: somebody has to retry the copy or drop that destination.
        case failedCopies([CopyStatus])
        /// The archive has no copies recorded at all, so there is nothing to have verified. A
        /// separate case rather than `waiting([])`, because "all zero copies verified" is exactly
        /// the arithmetic that would delete a project folder whose archive never left this Mac.
        case noCopiesRecorded

        public var movesOriginalToBin: Bool { self == .move }

        public var blockers: [CopyStatus] {
            switch self {
            case .waiting(let blockers): blockers
            case .failedCopies(let failures): failures
            case .keepingOriginal, .move, .noCopiesRecorded: []
            }
        }

        /// Whether the user may take the wait on themselves (see `binVerdict`). Only a wait made up
        /// entirely of copies whose bytes are already complete and checksummed here qualifies: a
        /// `pending` or `copying` copy has not been read back at all, and a failure is not a wait.
        public var isOverridable: Bool {
            guard case .waiting(let blockers) = self else { return false }
            return !blockers.isEmpty && blockers.allSatisfy { $0.state.hasLandedLocally }
        }

        /// Sentence case, no trailing full stop: the house style of `DestinationRejection.message`
        /// and `RestoreReport.SkipReason.message`.
        public var message: String {
            switch self {
            case .keepingOriginal:
                "The original project folder stays where it is"
            case .move:
                "Every copy is verified, so the original can go to the Bin"
            case .waiting(let blockers):
                "Still waiting for \(Self.names(blockers)) to finish verifying"
            case .failedCopies(let failures):
                "The copy to \(Self.names(failures)) failed, so the original stays where it is"
            case .noCopiesRecorded:
                "This archive has not been copied to a destination yet"
            }
        }

        private static func names(_ copies: [CopyStatus]) -> String {
            let names = copies.map(\.destinationName)
            guard let last = names.last else { return "nothing" }
            if names.count == 1 { return last }
            return names.dropLast().joined(separator: ", ") + " and " + last
        }
    }

    /// DESIGN.md §6.5, as a pure function over the `archive_copy` states.
    ///
    /// ## What happens when a cloud copy never settles
    ///
    /// §6.5 says the original moves "once all copies verify", and a folder in a cloud sync folder
    /// may sit at `syncing` for hours, or for ever if the user is offline or out of quota. The
    /// three honest options were: time out and move anyway, block for ever, or block with a manual
    /// override. **This blocks, with an override the user has to take deliberately, and never a
    /// timeout.**
    ///
    /// - A timeout would turn "we checked" into "we assumed" at exactly the moment the only other
    ///   copy of the project is deleted. Principle 4 exists to stop that, and a clock is not
    ///   evidence about bytes.
    /// - Blocking for ever with no way out is almost as bad in the other direction: `syncing` is
    ///   **already** as verified as Shelf can make it — step 4 read the file back and checksummed
    ///   it here — and what is outstanding is a vendor transfer Shelf is forbidden to observe
    ///   (principle 6). A wait with no end would be Shelf pretending to know something it cannot.
    /// - So the wait persists until the copy verifies, the UI says which destination it is waiting
    ///   for, and `isOverridable` tells the UI whether it may offer "move it anyway". The override
    ///   is only ever offered for copies that have landed locally, never for `pending`, `copying`
    ///   or `failed`, and it is the user's decision rather than a policy Shelf applies silently.
    ///
    /// Note what the Bin move is not: a delete. The folder goes to the user's Bin, so even the
    /// overridden case is recoverable until they empty it — which is why an override is defensible
    /// at all, and why nothing here deletes anything.
    public static func binVerdict(
        choice: OriginalChoice,
        copies: [CopyStatus],
        override: BinOverride = .none
    ) -> BinVerdict {
        guard choice == .moveToBin else { return .keepingOriginal }
        guard !copies.isEmpty else { return .noCopiesRecorded }

        let failures = copies.filter { $0.state == .failed }
        guard failures.isEmpty else { return .failedCopies(failures) }

        let unverified = copies.filter { !$0.state.isVerified }
        guard !unverified.isEmpty else { return .move }

        if case .userAcceptedSyncingCopies = override,
           unverified.allSatisfy({ $0.state.hasLandedLocally }) {
            return .move
        }
        return .waiting(blockers: unverified)
    }
}

// MARK: - What `project.folder_path` holds afterwards (GitHub #38)

extension ArchiveAfterwards {
    /// The prefix of a folder path that no longer names a folder.
    ///
    /// **The hazard.** `ScanStatements.upsertProject` is `INSERT … ON CONFLICT(folder_path) DO
    /// UPDATE` and deliberately does not reset `status` or `archived`, because a rescan must never
    /// overwrite user data. Once §6.5 moves the original folder to the Bin, the archived project's
    /// row still carries the path of a folder that is gone — and exporting a new project to that
    /// same path is a perfectly normal thing to do next. The scan then *merges* the new project
    /// into the archived row: it arrives already archived, carrying somebody else's notes, tags and
    /// rating, and the `archive` rows now claim to describe it.
    ///
    /// **The rule.** When, and only when, the original folder goes to the Bin, `project.folder_path`
    /// is replaced by `shelf-archived:<project id>` and the real path is kept on
    /// `archive.original_folder_path`, which the v5 schema added for this. The new project at the
    /// old path then conflicts with nothing and gets its own row, which is #38's test.
    ///
    /// **Why this shape of sentinel.** It has to be three things at once:
    ///
    /// - *Unique*, because `folder_path` is unique and two archived projects must not collide. The
    ///   project's own row id is the only identifier already guaranteed unique and stable.
    /// - *Impossible as a real path*: every stored folder path comes from a `URL` and therefore
    ///   begins with `/`. This does not, and it carries a `:`, which `RestoreRelativePath` refuses
    ///   in a path component anyway. So it can never equal a scanned folder, and — the part that
    ///   matters for `DestinationPolicy`, which reads `project.folder_path` to keep destinations out
    ///   of project trees — it can never be a prefix of one either.
    /// - *Recognisable*, so the UI and `pruneProjects` can tell "archived and gone" from "the drive
    ///   is unplugged" without joining to `archive`.
    ///
    /// The alternative #38 offered — making the upsert skip `archived = 1` rows — was not taken.
    /// `upsertProject` ends in `RETURNING id`, and a `DO UPDATE … WHERE` that declines to update
    /// returns no row at all, so `LibraryStore.save` would throw `upsertReturnedNoRow` on the first
    /// rescan of every archived project whose folder is still there. The sentinel also answers a
    /// question the skip does not: where the folder *was*.
    public static let retiredFolderPathPrefix = "shelf-archived:"

    /// `shelf-archived:42`. Never a path; see `retiredFolderPathPrefix`.
    public static func retiredFolderPath(projectID: Int64) -> String {
        "\(retiredFolderPathPrefix)\(projectID)"
    }

    /// Whether this project's folder went to the Bin, answered from the path alone.
    public static func isRetiredFolderPath(_ path: String) -> Bool {
        path.hasPrefix(retiredFolderPathPrefix) && retiredProjectID(forFolderPath: path) != nil
    }

    /// The project id inside a retired path, so a row read back can be checked against itself.
    public static func retiredProjectID(forFolderPath path: String) -> Int64? {
        guard path.hasPrefix(retiredFolderPathPrefix) else { return nil }
        return Int64(path.dropFirst(retiredFolderPathPrefix.count))
    }
}

// MARK: - Listening copies

extension ArchiveAfterwards {
    /// DESIGN.md §6.5: "compressed high quality (AAC ~256 kbps, the default) or the original WAV".
    public enum ListeningFormat: Sendable, Equatable, Hashable {
        /// AAC in an `.m4a` container. The bit rate travels with the choice because it is in the
        /// file name: changing it has to produce a different file, not quietly reuse the old one.
        case compressed(kilobitsPerSecond: Int)
        /// The bounce exactly as it is, copied byte for byte. §6.5's "or the original WAV", except
        /// that a bounce can also be an AIFF or an MP3 (§4.9), so nothing here says WAV.
        case original

        public static let defaultKilobitsPerSecond = 256
        public static let `default` = ListeningFormat.compressed(
            kilobitsPerSecond: defaultKilobitsPerSecond)

        public var label: String {
            switch self {
            case .compressed(let rate): "AAC \(rate) kbps"
            case .original: "The original file"
            }
        }
    }

    /// One bounce's listening copy: what to encode, and where it goes.
    public struct ListeningCopy: Sendable, Equatable, Identifiable {
        public var bounceID: Int64
        /// The bounce as it is now. Read, never moved: after the Bin move it is the only copy of
        /// that audio outside the zip, which is the whole point of keeping one.
        public var sourcePath: String
        /// Inside the plan's folder. Content-addressed, like `LibraryStore.peaksFileURL`.
        public var fileName: String
        public var format: ListeningFormat
        /// What the file is expected to weigh, for step 5's "size kept on this Mac" (§3.7). `nil`
        /// when the bounce has no duration yet, because then there is nothing to multiply.
        public var estimatedBytes: Int64?

        public var id: Int64 { bounceID }

        public init(
            bounceID: Int64,
            sourcePath: String,
            fileName: String,
            format: ListeningFormat,
            estimatedBytes: Int64?
        ) {
            self.bounceID = bounceID
            self.sourcePath = sourcePath
            self.fileName = fileName
            self.format = format
            self.estimatedBytes = estimatedBytes
        }
    }

    /// Every listening copy step 5 is going to keep, decided before anything is encoded.
    ///
    /// The encoding itself is AVFoundation and so cannot live in this target at all (DESIGN.md §2);
    /// `ListeningCopyEncoding` is the seam. What is decided here is everything that can be got
    /// wrong without an audio engine: which bounces, in what format, under what name, in a folder
    /// that is Shelf's own rather than the project's (principle 2).
    public struct ListeningCopyPlan: Sendable, Equatable {
        public enum SkipReason: String, Sendable, Equatable {
            /// No `bounce.hash`, so there is no content-addressed name to write under. The analysis
            /// pass hashes every bounce it sees, so this means the bounce has not been analysed yet
            /// rather than that anything is wrong.
            case noContentHash
            case noPath
        }

        public struct Skipped: Sendable, Equatable {
            public var bounceID: Int64
            public var reason: SkipReason

            public init(bounceID: Int64, reason: SkipReason) {
                self.bounceID = bounceID
                self.reason = reason
            }
        }

        /// `~/Library/Application Support/Shelf/listening`, beside the database and the peaks.
        public var folder: URL
        public var format: ListeningFormat
        /// To encode or copy, in the order the bounces were given (newest first, as §3.2 tabs them).
        public var copies: [ListeningCopy]
        /// Bounces whose row already names exactly the file this plan would write. Re-encoding them
        /// would spend minutes to produce the same bytes under the same name.
        public var alreadyKept: [Int64]
        public var skipped: [Skipped]

        public init(
            folder: URL,
            format: ListeningFormat,
            copies: [ListeningCopy],
            alreadyKept: [Int64],
            skipped: [Skipped]
        ) {
            self.folder = folder
            self.format = format
            self.copies = copies
            self.alreadyKept = alreadyKept
            self.skipped = skipped
        }

        public func url(of copy: ListeningCopy) -> URL {
            folder.appendingPathComponent(copy.fileName, isDirectory: false)
        }

        /// What the copies are expected to add to the Mac, counting only the ones that can be
        /// estimated. `unknownSizeCount` says how many are missing from the total, so a UI can
        /// write "about 180 MB, plus 2 not yet analysed" instead of a number that quietly lies.
        public var estimatedBytes: Int64 {
            copies.reduce(0) { $0 + ($1.estimatedBytes ?? 0) }
        }

        public var unknownSizeCount: Int {
            copies.filter { $0.estimatedBytes == nil }.count
        }
    }

    /// The folder listening copies are kept in, named once here.
    public static let listeningCopiesFolderName = "listening"

    /// Decides the listening copies for one project's bounces (DESIGN.md §6.5).
    ///
    /// Pure: no `FileManager`, no clock. `alreadyKept` is answered from `BounceRecord`
    /// `listeningCopyPath` rather than from the disk, so the decision is testable; the runner still
    /// has to cope with a row that names a file somebody deleted, which it finds out by trying.
    public static func listeningCopyPlan(
        bounces: [BounceRecord],
        format: ListeningFormat = .default,
        folder: URL
    ) -> ListeningCopyPlan {
        var copies: [ListeningCopy] = []
        var alreadyKept: [Int64] = []
        var skipped: [ListeningCopyPlan.Skipped] = []

        for bounce in bounces {
            guard let bounceID = bounce.id else { continue }
            guard !bounce.path.isEmpty else {
                skipped.append(.init(bounceID: bounceID, reason: .noPath))
                continue
            }
            guard let hash = bounce.hash,
                  let fileName = listeningCopyFileName(
                    hash: hash,
                    format: format,
                    sourcePath: bounce.path)
            else {
                skipped.append(.init(bounceID: bounceID, reason: .noContentHash))
                continue
            }

            let target = folder.appendingPathComponent(fileName, isDirectory: false)
            if let kept = bounce.listeningCopyPath,
               PathKey.normalise(kept) == PathKey.make(target) {
                alreadyKept.append(bounceID)
                continue
            }

            copies.append(ListeningCopy(
                bounceID: bounceID,
                sourcePath: PathKey.normalise(bounce.path),
                fileName: fileName,
                format: format,
                estimatedBytes: estimatedBytes(
                    format: format,
                    duration: bounce.duration,
                    sourceBytes: bounce.size)))
        }

        return ListeningCopyPlan(
            folder: folder,
            format: format,
            copies: copies,
            alreadyKept: alreadyKept,
            skipped: skipped)
    }

    /// `<sha256>-256.m4a`, or `<sha256>.wav` for an untouched original.
    ///
    /// Content-addressed for the reason `LibraryStore.peaksFileURL` is: the name is derived from the
    /// audio, so two projects that share a bounce share one file, a re-exported bounce gets a new
    /// name instead of overwriting the old one (principle 3), and a stale row can be recognised as
    /// stale. The bit rate is in the name because the same audio at 128 and at 256 kbps are two
    /// different files and must not share one.
    ///
    /// `nil` when the hash is not a hash — the same guard, and the same reason, as `peaksFileURL`:
    /// a truncated or mistyped digest must not be allowed to name a file.
    public static func listeningCopyFileName(
        hash: String,
        format: ListeningFormat,
        sourcePath: String
    ) -> String? {
        let name = hash.lowercased()
        guard (16...128).contains(name.count),
              name.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { return nil }

        switch format {
        case .compressed(let rate):
            return "\(name)-\(rate).m4a"
        case .original:
            let extensionPart = URL(fileURLWithPath: sourcePath).pathExtension.lowercased()
            return extensionPart.isEmpty ? name : "\(name).\(extensionPart)"
        }
    }

    /// Bytes per second times seconds. AAC's container adds a few kilobytes of headers and index,
    /// which is below the rounding on any size this is shown at, so it is not modelled.
    static func estimatedBytes(
        format: ListeningFormat,
        duration: Double?,
        sourceBytes: Int64
    ) -> Int64? {
        switch format {
        case .compressed(let kilobitsPerSecond):
            guard let duration, duration > 0, duration.isFinite else { return nil }
            return Int64((duration * Double(kilobitsPerSecond) * 1000) / 8)
        case .original:
            // A byte-for-byte copy, so this is not an estimate at all.
            return sourceBytes
        }
    }
}

/// The half of a listening copy ShelfCore cannot do.
///
/// Encoding AAC means AVFoundation, which is Darwin-only, so every implementation lives in
/// `ShelfPlatform` or the app (DESIGN.md §2). The protocol is here so the plan and the runner can be
/// written against it, and so a test can keep a project's bounces untouched while pretending to
/// encode them.
///
/// The contract, which an implementation must keep for principle 3 to survive: write to a temporary
/// name and `moveItem` into place, so nothing is ever overwritten; and never write anywhere but the
/// folder the plan names, which is Shelf's own (principle 2).
public protocol ListeningCopyEncoding: Sendable {
    /// Produces `target` from `source` in `copy.format`, returning the bytes written.
    func encode(_ copy: ArchiveAfterwards.ListeningCopy, from source: URL, to target: URL) throws -> Int64
}

extension LibraryStore {
    /// Where listening copies are kept: beside the database, like the waveform peaks, and never
    /// inside a project folder (DESIGN.md §2 and principle 2). Injected with the database path, so
    /// tests get their own.
    public var listeningCopiesDirectory: URL {
        database.fileURL
            .deletingLastPathComponent()
            .appendingPathComponent(ArchiveAfterwards.listeningCopiesFolderName, isDirectory: true)
    }
}

// MARK: - Writing step 5 down

public enum ArchiveAfterwardsError: Error, Equatable, Sendable, CustomStringConvertible {
    case unknownProject(id: Int64)
    case unknownArchive(id: Int64)
    /// The archive named belongs to a different project, so recording the Bin move against it
    /// would file the vanished folder's path under somebody else's archive.
    case archiveBelongsToAnotherProject(archiveID: Int64, projectID: Int64)
    /// A project row already holds the folder an unarchive landed in. `project.folder_path` is
    /// unique, so this has to be refused rather than merged — the mirror image of GitHub #38.
    case folderPathInUse(path: String)

    public var description: String {
        switch self {
        case .unknownProject(let id):
            "There is no project with id \(id)."
        case .unknownArchive(let id):
            "There is no archive with id \(id)."
        case .archiveBelongsToAnotherProject(let archiveID, let projectID):
            "Archive \(archiveID) does not belong to project \(projectID)."
        case .folderPathInUse(let path):
            "Another project in the library is already at \(path)."
        }
    }
}

/// The database writes step 5 and unarchive make (DESIGN.md §6.5, GitHub #35 and #38).
///
/// Built straight from the `ShelfDatabase` rather than reached through an accessor on it, because
/// adding one would mean editing `ShelfDatabase.swift`, which this unit does not own.
public struct ArchiveAfterwardsStore: Sendable {
    let database: ShelfDatabase
    var pool: DatabasePool { database.pool }

    public init(database: ShelfDatabase) {
        self.database = database
    }

    // MARK: - Reading the copies

    /// The `archive_copy` rows for one archive, as `binVerdict` wants them.
    ///
    /// Ordered by when the user added each destination, which is the order the cards are in
    /// (`DestinationStore.destinations`), so a list of blockers reads in the same order as the
    /// screen it is shown next to. Removed destinations are included: §3.7 keeps showing an
    /// archived project's copies for good, and a copy on a folder the user has stopped backing up
    /// to is still a copy that verified.
    public func copyStatuses(archiveID: Int64) async throws -> [ArchiveAfterwards.CopyStatus] {
        try await pool.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT c.destination_id, c.state, c.verified_at, c.message, d.name, d.kind
                    FROM archive_copy c
                    JOIN destination d ON d.id = c.destination_id
                    WHERE c.archive_id = ?
                    ORDER BY d.added_at, d.id
                    """,
                arguments: [archiveID])
            return rows.map { row in
                let state: String = row["state"]
                let kind: String = row["kind"]
                return ArchiveAfterwards.CopyStatus(
                    destinationID: row["destination_id"],
                    destinationName: row["name"],
                    kind: DestinationKind(rawValue: kind) ?? .external,
                    // A state this build does not know cannot be read as `verified`: it becomes
                    // `pending`, which blocks the Bin move and cannot be overridden. The quiet
                    // wrong answer here would delete a project folder.
                    state: ArchiveAfterwards.CopyState(rawValue: state) ?? .pending,
                    verifiedAt: row["verified_at"],
                    message: row["message"])
            }
        }
    }

    /// Where the project folder was before §6.5 moved it to the Bin.
    public func originalFolderPath(archiveID: Int64) async throws -> String? {
        try await pool.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT original_folder_path FROM archive WHERE id = ?",
                arguments: [archiveID])
        }
    }

    // MARK: - Writing

    /// DESIGN.md §6.5: "The project stays in the library with status **Archived**".
    ///
    /// Used on its own when the user keeps the original folder. The folder is still there, so
    /// `folder_path` must stay real and every rescan must keep finding it; only the status moves.
    public func markArchived(projectID: Int64) async throws {
        try await pool.write { db in
            try db.execute(
                sql: "UPDATE project SET status = ?, archived = 1 WHERE id = ?",
                arguments: [ProjectStatus.archived.rawValue, projectID])
            if db.changesCount == 0 { throw ArchiveAfterwardsError.unknownProject(id: projectID) }
        }
    }

    /// Records that the original folder has gone to the Bin: the project is marked archived and its
    /// `folder_path` is retired, with the real path kept on the archive row (GitHub #38).
    ///
    /// Called **after** the folder has actually moved, because the move is `FileManager.trashItem`
    /// and happens in the app. Nothing here re-decides whether it was allowed to: that is
    /// `ArchiveAfterwards.binVerdict`, which the wizard consults first, and duplicating the
    /// judgement in the write path would mean two rules to keep in step.
    ///
    /// One transaction, and the archive row is stamped *before* the path is cleared, so there is no
    /// instant at which the folder's location is recorded nowhere. Idempotent: calling it again
    /// returns the same sentinel and touches nothing, because a retried Bin move must not file the
    /// sentinel itself as the original path.
    ///
    /// `project_backup_identity.folder_path` is retired alongside it. That table is keyed by folder
    /// path and `SnapshotStore.adoptIdentity` matches on it, so a new project exported to the old
    /// path would otherwise adopt the archived project's backup identity and inherit its whole
    /// snapshot history — #38's hazard again, one table along. The archived project keeps its
    /// history through `project.backup_id`, which is not path-keyed.
    @discardableResult
    public func recordBinMove(projectID: Int64, archiveID: Int64) async throws -> String {
        try await pool.write { db in
            guard let current = try String.fetchOne(
                db,
                sql: "SELECT folder_path FROM project WHERE id = ?",
                arguments: [projectID])
            else {
                throw ArchiveAfterwardsError.unknownProject(id: projectID)
            }
            guard let owner = try Int64.fetchOne(
                db,
                sql: "SELECT project_id FROM archive WHERE id = ?",
                arguments: [archiveID])
            else {
                throw ArchiveAfterwardsError.unknownArchive(id: archiveID)
            }
            guard owner == projectID else {
                throw ArchiveAfterwardsError.archiveBelongsToAnotherProject(
                    archiveID: archiveID, projectID: projectID)
            }

            let sentinel = ArchiveAfterwards.retiredFolderPath(projectID: projectID)
            guard !ArchiveAfterwards.isRetiredFolderPath(current) else { return sentinel }

            try db.execute(
                sql: """
                    UPDATE archive SET original_folder_path = COALESCE(original_folder_path, ?)
                    WHERE id = ?
                    """,
                arguments: [current, archiveID])
            try db.execute(
                sql: "UPDATE project SET folder_path = ?, status = ?, archived = 1 WHERE id = ?",
                arguments: [sentinel, ProjectStatus.archived.rawValue, projectID])
            try db.execute(
                sql: "UPDATE project_backup_identity SET folder_path = ? WHERE folder_path = ?",
                arguments: [sentinel, current])
            return sentinel
        }
    }

    /// Puts an unarchived project back in the library at the folder it was extracted into, with
    /// status Finished (DESIGN.md §6's closing paragraph).
    ///
    /// The status is the spec's; the path is the undoing of `recordBinMove`. Refused rather than
    /// merged when another project row already holds that folder: that is #38's hazard pointing the
    /// other way, and the extracted folder has a name no other project should have (§3.6 never
    /// overwrites).
    ///
    /// `project_backup_identity` is deliberately **not** moved back. A restored folder is a new
    /// folder with a new name, and silently re-pointing years of snapshot history at a copy is a
    /// decision for the user through `SnapshotStore.moveIdentity`, not a side effect of extracting
    /// a zip.
    public func recordUnarchive(projectID: Int64, folderPath: String) async throws {
        let key = PathKey.normalise(folderPath)
        try await pool.write { db in
            let clash = try Int64.fetchOne(
                db,
                sql: "SELECT id FROM project WHERE folder_path = ? AND id <> ?",
                arguments: [key, projectID])
            if clash != nil { throw ArchiveAfterwardsError.folderPathInUse(path: key) }
            try db.execute(
                sql: "UPDATE project SET folder_path = ?, status = ?, archived = 0 WHERE id = ?",
                arguments: [key, ProjectStatus.finished.rawValue, projectID])
            if db.changesCount == 0 { throw ArchiveAfterwardsError.unknownProject(id: projectID) }
        }
    }
}
