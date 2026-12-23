import Foundation

/// Everything "Restore to this Mac" is going to do, decided before a byte moves (DESIGN.md §6's
/// closing paragraph and §3.7's "Before you restore", GitHub #35).
///
/// This is the archive's answer to `ArchiveCollectPlan`: the work — copying a zip off a share,
/// extracting it, re-parsing the sets — is uninteresting, and every decision that can be got wrong
/// is made here, without a disk. Which destination is read from, where the project lands, whether
/// it will fit, and which of the four §3.7 facts are bad enough to stop the restore are all pure
/// functions over values a test can invent.
///
/// Two of them are worth stating up front:
///
/// - **Nothing is overwritten** (principle 3). The folder name comes from `RestoreFolderName`, the
///   same one a snapshot restore uses, and for the same reason: the extraction is performed by the
///   `createDirectory(withIntermediateDirectories: false)`-and-retry loop in `RestoreRunner`, so
///   there is no existence test to race. This plan can therefore only name the *first* candidate;
///   the folder that actually appears may carry a counter.
/// - **A plan is not a promise.** Free space, reachability and the installed Live version are all
///   read at a moment that has passed by the time the user presses the button. The blockers exist
///   to stop an obviously doomed restore, not to make a successful one a certainty.
public struct UnarchivePlan: Sendable, Equatable {
    /// Where the extracted project will be created, which §3.7 shows as "restore location".
    public var location: Location
    /// The first folder name that will be tried inside `location`.
    public var folderName: String
    /// The copy the zip is read from, or `nil` when none can be.
    public var source: Source?
    /// The other usable copies, best first. §3.7: restore "falls back to the others".
    public var fallbacks: [Source]
    /// Copies that were not considered, and why, so §3.7 can still list every destination.
    public var skippedSources: [SkippedSource]
    public var zipBytes: Int64
    /// What the extracted project is expected to weigh, from the archive's own record of its
    /// contents when there is one and `UnarchivePlanner.assumedExpansion` when there is not.
    public var extractedBytes: Int64
    /// §3.7's "free space needed vs available", measured where the project lands.
    public var room: DestinationRoom
    public var liveVersion: LiveVersionCheck
    public var plugins: PluginCheck
    /// What stops the restore. Empty means it may start.
    public var blockers: [Blocker]
    /// What the user should know but does not have to fix.
    public var warnings: [Warning]

    public var canProceed: Bool { blockers.isEmpty }

    public init(
        location: Location,
        folderName: String,
        source: Source?,
        fallbacks: [Source],
        skippedSources: [SkippedSource],
        zipBytes: Int64,
        extractedBytes: Int64,
        room: DestinationRoom,
        liveVersion: LiveVersionCheck,
        plugins: PluginCheck,
        blockers: [Blocker],
        warnings: [Warning]
    ) {
        self.location = location
        self.folderName = folderName
        self.source = source
        self.fallbacks = fallbacks
        self.skippedSources = skippedSources
        self.zipBytes = zipBytes
        self.extractedBytes = extractedBytes
        self.room = room
        self.liveVersion = liveVersion
        self.plugins = plugins
        self.blockers = blockers
        self.warnings = warnings
    }
}

// MARK: - Where the zip is read from

extension UnarchivePlan {
    /// One `archive_copy` row, its destination, and what the last probe found. The planner's input.
    ///
    /// `connection` is passed in rather than probed here: the facts come from
    /// `ShelfPlatform.DestinationProber` and the judgement from `DestinationStatusRules.classify`,
    /// so by the time a candidate exists the question "is this folder reachable" has already been
    /// answered by code that can be tested without hardware. This type is what makes "the fastest
    /// reachable destination is chosen and a disconnected one is skipped" a unit test.
    public struct Candidate: Sendable, Equatable {
        public var destinationID: Int64
        public var destinationName: String
        public var kind: DestinationKind
        /// `DestinationRecord.removedAt != nil`.
        public var isRemoved: Bool
        /// `archive_copy.path`: where the zip is, as step 4 wrote it.
        public var zipPath: String
        public var state: ArchiveAfterwards.CopyState
        public var verifiedAt: Date?
        public var connection: DestinationConnection

        public init(
            destinationID: Int64,
            destinationName: String,
            kind: DestinationKind,
            isRemoved: Bool = false,
            zipPath: String,
            state: ArchiveAfterwards.CopyState,
            verifiedAt: Date? = nil,
            connection: DestinationConnection
        ) {
            self.destinationID = destinationID
            self.destinationName = destinationName
            self.kind = kind
            self.isRemoved = isRemoved
            self.zipPath = zipPath
            self.state = state
            self.verifiedAt = verifiedAt
            self.connection = connection
        }
    }

    /// A copy the restore may actually read.
    public struct Source: Sendable, Equatable, Identifiable {
        public var destinationID: Int64
        public var destinationName: String
        public var kind: DestinationKind
        public var zipPath: String
        public var state: ArchiveAfterwards.CopyState
        public var verifiedAt: Date?

        public var id: Int64 { destinationID }

        public init(
            destinationID: Int64,
            destinationName: String,
            kind: DestinationKind,
            zipPath: String,
            state: ArchiveAfterwards.CopyState,
            verifiedAt: Date? = nil
        ) {
            self.destinationID = destinationID
            self.destinationName = destinationName
            self.kind = kind
            self.zipPath = zipPath
            self.state = state
            self.verifiedAt = verifiedAt
        }

        public init(_ candidate: Candidate) {
            self.init(
                destinationID: candidate.destinationID,
                destinationName: candidate.destinationName,
                kind: candidate.kind,
                zipPath: candidate.zipPath,
                state: candidate.state,
                verifiedAt: candidate.verifiedAt)
        }
    }

    public struct SkippedSource: Sendable, Equatable {
        public enum Reason: Sendable, Equatable {
            /// The drive is not plugged in, the share is not mounted, or the folder has gone.
            case notReachable(DestinationConnection)
            /// The copy never finished, or finished badly. A `pending` or `copying` zip may be
            /// half-written, and a `failed` one is a copy that is known not to be trustworthy;
            /// reading either is how a restore produces a project with silent clips.
            case copyNotUsable(ArchiveAfterwards.CopyState)
            /// The user took this destination out of Shelf. The folder may well still hold the zip
            /// — §3.7 keeps showing it — but Shelf does not reach into a folder somebody has
            /// withdrawn without being asked to, so it is offered rather than chosen.
            case destinationRemoved
        }

        public var destinationID: Int64
        public var destinationName: String
        public var reason: Reason

        public init(destinationID: Int64, destinationName: String, reason: Reason) {
            self.destinationID = destinationID
            self.destinationName = destinationName
            self.reason = reason
        }

        /// Sentence case, no trailing full stop, like `RestoreReport.SkipReason.message`.
        public var message: String {
            switch reason {
            case .notReachable(let connection):
                "\(destinationName) is not available (\(connection.label.lowercased()))"
            case .copyNotUsable(let state):
                "The copy on \(destinationName) is \(state.label.lowercased()), not verified"
            case .destinationRemoved:
                "\(destinationName) was removed from Shelf"
            }
        }
    }
}

// MARK: - Where the project lands

extension UnarchivePlan {
    /// §6: "extract into the Projects folder". Settings allows several library folders and permits
    /// none, so "the Projects folder" is not always a thing that exists (GitHub #35's second
    /// hazard).
    public enum Location: Sendable, Equatable {
        case folder(URL)
        /// Several library folders and nothing to prefer between them. The user chooses; Shelf does
        /// not pick one of somebody's roots at random and extract several GB into it.
        case needsChoice([URL])
        /// No library folder at all. Nothing to be done but ask for one.
        case noLibraryFolder

        public var folder: URL? {
            if case .folder(let url) = self { return url }
            return nil
        }
    }

    /// Decides where an unarchived project goes.
    ///
    /// In order: the folder the user picked; the folder the project was in when it was archived,
    /// when that is still inside a library folder; the only library folder there is; otherwise the
    /// user is asked. Going back where it came from is the answer that needs least explanation —
    /// `archive.original_folder_path` records it precisely, and a project restored next to its
    /// siblings is where the user will look for it. It is checked against the library folders
    /// rather than used blindly so that a project archived from a drive that is no longer part of
    /// the library does not quietly restore onto it.
    public static func restoreLocation(
        libraryFolders: [URL],
        originalFolderPath: String? = nil,
        preferredFolder: URL? = nil
    ) -> Location {
        if let preferredFolder { return .folder(preferredFolder) }

        let roots = libraryFolders.map(PathKey.make)
        if let originalFolderPath, let parent = PathKey.parent(of: PathKey.normalise(originalFolderPath)) {
            for (index, root) in roots.enumerated()
            where parent == root || PathKey.relativeComponents(of: parent, under: root) != nil {
                // The library folder is only used to vouch for the parent, so a project archived
                // from `<root>/My Projects` restores into `My Projects` and not into the root.
                _ = index
                return .folder(PathKey.url(parent))
            }
        }

        switch libraryFolders.count {
        case 0: return .noLibraryFolder
        case 1: return .folder(libraryFolders[0])
        default: return .needsChoice(libraryFolders)
        }
    }
}

// MARK: - The rest of the §3.7 pre-flight

extension UnarchivePlan {
    /// §3.7: "installed Live version vs saved version".
    ///
    /// Only one direction is worth saying anything about. Live opens a set saved by an older
    /// version, so an installed version that is newer is simply fine; a set saved by a *newer* Live
    /// than the one installed may not open at all, and the user can do something about that before
    /// spending twenty minutes extracting. It is never a blocker: the samples and bounces in the
    /// zip are worth having either way.
    public struct LiveVersionCheck: Sendable, Equatable {
        public enum Verdict: String, Sendable, Equatable {
            case fine
            case installedIsOlder
            /// One of the two versions is absent or not a version. Best effort, like §4.7's plugin
            /// versions: showing nothing beats showing something wrong.
            case unknown
        }

        /// As the `.als` recorded it: `Ableton Live 12.4.17` (§4.2's `Creator`).
        public var saved: String?
        public var installed: String?
        public var verdict: Verdict

        public init(saved: String?, installed: String?, verdict: Verdict) {
            self.saved = saved
            self.installed = installed
            self.verdict = verdict
        }
    }

    /// One plugin the archived project needs, with the verdict somebody else already reached.
    ///
    /// The matching is `PluginMatcher`'s job and is not redone here: it needs the parsed plugin
    /// identities and the installed-plugin scan, both of which the caller has, and a second
    /// implementation of "is this plugin installed" is a second set of answers to keep in step.
    public struct PluginRequirement: Sendable, Equatable {
        public var name: String
        public var format: ALSPluginFormat?
        public var status: PluginStatus

        public init(name: String, format: ALSPluginFormat? = nil, status: PluginStatus) {
            self.name = name
            self.format = format
            self.status = status
        }
    }

    /// §3.7: "plugins installed vs required".
    public struct PluginCheck: Sendable, Equatable {
        public var requirements: [PluginRequirement]

        public init(requirements: [PluginRequirement] = []) {
            self.requirements = requirements
        }

        public var requiredCount: Int { requirements.count }

        public var installedCount: Int {
            requirements.filter { $0.status == .installed }.count
        }

        /// Named once each, in the order they were given: a plugin used in three formats is one
        /// missing plugin to a person.
        public var missingNames: [String] { names(matching: .missing) }
        public var olderVersionNames: [String] { names(matching: .olderVersion) }

        private func names(matching status: PluginStatus) -> [String] {
            var seen: Set<String> = []
            var names: [String] = []
            for requirement in requirements where requirement.status == status {
                if seen.insert(requirement.name).inserted { names.append(requirement.name) }
            }
            return names
        }
    }

    /// What stops a restore before it starts.
    public enum Blocker: Sendable, Equatable {
        case noUsableCopy
        case noLibraryFolder
        case restoreLocationNotChosen(count: Int)
        case notEnoughFreeSpace(neededBytes: Int64, availableBytes: Int64)

        /// Sentence case, no trailing full stop. Byte counts are left as numbers: formatting them
        /// is locale work and this target builds on Linux (see `ProjectHealthCard`).
        public var message: String {
            switch self {
            case .noUsableCopy:
                "None of this archive's copies can be read right now"
            case .noLibraryFolder:
                "Shelf has no library folder to restore the project into"
            case .restoreLocationNotChosen(let count):
                "Choose which of your \(count) library folders the project should go in"
            case .notEnoughFreeSpace(let needed, let available):
                "The restore needs \(needed) bytes and \(available) are free"
            }
        }
    }

    /// What the user should know, and may well not care about.
    public enum Warning: Sendable, Equatable {
        /// The volume did not report capacity. Deliberately not a blocker: refusing a restore
        /// because a share declines to answer is worse than trying it (`DestinationRoom.Verdict`).
        case freeSpaceUnknown
        case copyNotVerified(destinationName: String, state: ArchiveAfterwards.CopyState)
        case installedLiveIsOlder(saved: String, installed: String)
        case pluginsMissing(names: [String])
        /// §3.7 lists every destination; this is the count it will show as unavailable.
        case otherCopiesUnavailable(count: Int)

        public var message: String {
            switch self {
            case .freeSpaceUnknown:
                "Shelf could not find out how much space is free where the project will go"
            case .copyNotVerified(let name, let state):
                "The copy on \(name) is \(state.label.lowercased()), so it is read back and checked as it is restored"
            case .installedLiveIsOlder(let saved, let installed):
                "The set was saved in \(saved) and this Mac has \(installed)"
            case .pluginsMissing(let names):
                "\(names.count) plugin\(names.count == 1 ? "" : "s") used by this project are not installed: \(names.joined(separator: ", "))"
            case .otherCopiesUnavailable(let count):
                "\(count) other \(count == 1 ? "copy is" : "copies are") not available right now"
            }
        }
    }
}

// MARK: - Download zip only

extension UnarchivePlan {
    /// DESIGN.md §3.7's second button: "**Download zip only** just copies the zip to a chosen
    /// folder."
    ///
    /// Nothing else happens — no extraction, no parse, no status change, nothing written to the
    /// database. The user asked for the file, not for the project back.
    public struct Download: Sendable, Equatable {
        public var source: Source?
        public var skippedSources: [SkippedSource]
        /// The folder the user picked. Not checked against the destination rules: this is a
        /// one-off copy of one file, not a place Shelf will keep writing to.
        public var folder: URL
        /// The name the copy will be given, which is the zip's own unless something there already
        /// has it.
        public var fileName: String
        public var bytes: Int64
        public var room: DestinationRoom
        public var blockers: [Blocker]

        public var url: URL { folder.appendingPathComponent(fileName, isDirectory: false) }
        public var canProceed: Bool { blockers.isEmpty && source != nil }

        public init(
            source: Source?,
            skippedSources: [SkippedSource],
            folder: URL,
            fileName: String,
            bytes: Int64,
            room: DestinationRoom,
            blockers: [Blocker]
        ) {
            self.source = source
            self.skippedSources = skippedSources
            self.folder = folder
            self.fileName = fileName
            self.bytes = bytes
            self.room = room
            self.blockers = blockers
        }
    }
}

// MARK: - The planner

/// Turns the archive's copies and the state of this Mac into an `UnarchivePlan`.
///
/// Pure, in the way `ArchiveCollectPlanner` is pure: no `FileManager`, no `Date()`, no probing. The
/// facts it needs about the world — is the share mounted, how much space is free, which Live is
/// installed, which plugins are here — are gathered by code that can touch Darwin and passed in, so
/// every interesting answer, including "nothing is reachable" and "it will not fit", is reachable
/// from a test with no hardware and no clock.
public enum UnarchivePlanner {
    /// How much bigger the extracted project is than its zip, when the archive does not say.
    ///
    /// A Live project's bytes are overwhelmingly WAV, which deflates to roughly two thirds of its
    /// size, so the tree that comes out is about half as big again as the zip that went in. It is
    /// only ever a fallback — step 3 knows the real total and `ARCHIVE.txt` records every file — and
    /// it errs upwards on purpose: over-estimating asks the user to free a little more space, while
    /// under-estimating fills the volume halfway through writing a project they no longer have.
    public static let assumedExpansion = 1.5

    /// The §3.7 pre-flight, in one value.
    ///
    /// `now` and `timeZone` are injected because they name the folder (`RestoreFolderName`), and
    /// `availableBytesAtRestoreLocation` is the space where the project *lands* — not at the
    /// destination the zip is read from, which is the easy mistake to make here and would report
    /// the free space on somebody's NAS as the room for a restore onto their laptop.
    public static func plan(
        candidates: [UnarchivePlan.Candidate],
        displayName: String,
        zipBytes: Int64,
        uncompressedBytes: Int64? = nil,
        availableBytesAtRestoreLocation: Int64?,
        libraryFolders: [URL] = [],
        originalFolderPath: String? = nil,
        preferredFolder: URL? = nil,
        savedLiveVersion: String? = nil,
        installedLiveVersion: String? = nil,
        plugins: [UnarchivePlan.PluginRequirement] = [],
        now: Date,
        timeZone: TimeZone = .current
    ) -> UnarchivePlan {
        let choice = sources(among: candidates)
        let location = UnarchivePlan.restoreLocation(
            libraryFolders: libraryFolders,
            originalFolderPath: originalFolderPath,
            preferredFolder: preferredFolder)
        let extracted = extractedBytes(zipBytes: zipBytes, uncompressedBytes: uncompressedBytes)
        // The zip is copied onto this Mac, verified, and only then extracted (§6), so both exist at
        // once. Assuming they share a volume is the pessimistic reading, and the only one that is
        // safe when the staging folder and the library folder happen to be the same disk — which,
        // on a one-Mac setup, they almost always are.
        let room = DestinationStatusRules.room(
            forBytes: zipBytes + extracted,
            availableBytes: availableBytesAtRestoreLocation)
        let liveVersion = liveVersionCheck(saved: savedLiveVersion, installed: installedLiveVersion)
        let pluginCheck = UnarchivePlan.PluginCheck(requirements: plugins)

        var blockers: [UnarchivePlan.Blocker] = []
        if choice.chosen == nil { blockers.append(.noUsableCopy) }
        switch location {
        case .folder: break
        case .needsChoice(let candidates): blockers.append(.restoreLocationNotChosen(count: candidates.count))
        case .noLibraryFolder: blockers.append(.noLibraryFolder)
        }
        if room.verdict == .tooTight {
            blockers.append(.notEnoughFreeSpace(
                neededBytes: room.neededBytes,
                availableBytes: room.availableBytes ?? 0))
        }

        var warnings: [UnarchivePlan.Warning] = []
        if room.verdict == .unknown { warnings.append(.freeSpaceUnknown) }
        if let chosen = choice.chosen, !chosen.state.isVerified {
            warnings.append(.copyNotVerified(destinationName: chosen.destinationName, state: chosen.state))
        }
        if liveVersion.verdict == .installedIsOlder,
           let saved = liveVersion.saved, let installed = liveVersion.installed {
            warnings.append(.installedLiveIsOlder(saved: saved, installed: installed))
        }
        if !pluginCheck.missingNames.isEmpty {
            warnings.append(.pluginsMissing(names: pluginCheck.missingNames))
        }
        if !choice.skipped.isEmpty {
            warnings.append(.otherCopiesUnavailable(count: choice.skipped.count))
        }

        return UnarchivePlan(
            location: location,
            folderName: RestoreFolderName.make(
                displayName: displayName, restoredOn: now, timeZone: timeZone),
            source: choice.chosen,
            fallbacks: choice.fallbacks,
            skippedSources: choice.skipped,
            zipBytes: zipBytes,
            extractedBytes: extracted,
            room: room,
            liveVersion: liveVersion,
            plugins: pluginCheck,
            blockers: blockers,
            warnings: warnings)
    }

    /// §3.7's "Download zip only".
    ///
    /// `existingFileNames` is what is already in the chosen folder, so the copy can be given a name
    /// nothing there has — the same ` 2`-before-the-extension rule collect uses for a sample name
    /// collision, through the same `CollectedNames`. As everywhere else, the name is not a check
    /// that makes overwriting impossible: the runner writes to a temporary name and `moveItem`s,
    /// which has no overwriting form (principle 3). This only keeps the result legible.
    public static func downloadZipOnly(
        candidates: [UnarchivePlan.Candidate],
        zipName: String,
        zipBytes: Int64,
        into folder: URL,
        availableBytes: Int64?,
        existingFileNames: some Sequence<String> = [] as [String]
    ) -> UnarchivePlan.Download {
        let choice = sources(among: candidates)
        let room = DestinationStatusRules.room(forBytes: zipBytes, availableBytes: availableBytes)

        var blockers: [UnarchivePlan.Blocker] = []
        if choice.chosen == nil { blockers.append(.noUsableCopy) }
        if room.verdict == .tooTight {
            blockers.append(.notEnoughFreeSpace(
                neededBytes: room.neededBytes,
                availableBytes: room.availableBytes ?? 0))
        }

        var names = CollectedNames(reserving: existingFileNames)
        return UnarchivePlan.Download(
            source: choice.chosen,
            skippedSources: choice.skipped,
            folder: folder,
            fileName: names.claim(zipName),
            bytes: zipBytes,
            room: room,
            blockers: blockers)
    }

    // MARK: - Choosing a copy

    public struct SourceChoice: Sendable, Equatable {
        public var chosen: UnarchivePlan.Source?
        /// The remaining usable copies, in the order they would be tried.
        public var fallbacks: [UnarchivePlan.Source]
        public var skipped: [UnarchivePlan.SkippedSource]
    }

    /// DESIGN.md §6: "pick the fastest reachable destination (prefer a local or network one over a
    /// cloud folder)", and §3.7: "falls back to the others".
    ///
    /// The ranking is **verified before fast**, then `DestinationKind.restorePreference`, then the
    /// destination id so the order never depends on dictionary iteration. Putting the state first is
    /// the decision worth defending: a `syncing` copy on the NAS would be read sooner than a
    /// `verified` one in a cloud folder, but it is a copy Shelf has not finished checking, and
    /// principle 4 is the house rule that outranks speed. The restore re-checks the zip's checksum
    /// either way, so the cost of the slower choice is minutes and the cost of the faster one is a
    /// restored project nobody has verified.
    ///
    /// Nothing here looks at `volumeIsLocal` even though a probe reports it. "Fastest" is being
    /// taken as the user's own filing of the folder (principle 6: all three are plain folders), and
    /// a cloud sync folder is local by that measure — it is a directory on the boot disk — which is
    /// exactly the destination §6 says to prefer last.
    public static func sources(among candidates: [UnarchivePlan.Candidate]) -> SourceChoice {
        var usable: [UnarchivePlan.Candidate] = []
        var skipped: [UnarchivePlan.SkippedSource] = []

        for candidate in candidates {
            let reason: UnarchivePlan.SkippedSource.Reason?
            if candidate.isRemoved {
                reason = .destinationRemoved
            } else if !candidate.state.hasLandedLocally {
                reason = .copyNotUsable(candidate.state)
            } else if !candidate.connection.isReady {
                reason = .notReachable(candidate.connection)
            } else {
                reason = nil
            }

            if let reason {
                skipped.append(.init(
                    destinationID: candidate.destinationID,
                    destinationName: candidate.destinationName,
                    reason: reason))
            } else {
                usable.append(candidate)
            }
        }

        let ranked = usable
            .sorted { lhs, rhs in
                if lhs.state != rhs.state {
                    return stateRank(lhs.state) < stateRank(rhs.state)
                }
                if lhs.kind != rhs.kind {
                    return lhs.kind.restorePreference < rhs.kind.restorePreference
                }
                return lhs.destinationID < rhs.destinationID
            }
            .map(UnarchivePlan.Source.init)

        return SourceChoice(
            chosen: ranked.first,
            fallbacks: Array(ranked.dropFirst()),
            skipped: skipped)
    }

    /// Only the two states that reach the ranking appear here; the rest were skipped above.
    private static func stateRank(_ state: ArchiveAfterwards.CopyState) -> Int {
        state.isVerified ? 0 : 1
    }

    // MARK: - The numbers

    static func extractedBytes(zipBytes: Int64, uncompressedBytes: Int64?) -> Int64 {
        if let uncompressedBytes, uncompressedBytes > 0 { return uncompressedBytes }
        return Int64(Double(max(0, zipBytes)) * assumedExpansion)
    }

    /// Compares two `Creator` strings (§4.2) by their numbers alone.
    public static func liveVersionCheck(
        saved: String?,
        installed: String?
    ) -> UnarchivePlan.LiveVersionCheck {
        guard let savedNumbers = versionNumbers(saved), let installedNumbers = versionNumbers(installed) else {
            return .init(saved: saved, installed: installed, verdict: .unknown)
        }
        let count = max(savedNumbers.count, installedNumbers.count)
        for index in 0..<count {
            let savedPart = index < savedNumbers.count ? savedNumbers[index] : 0
            let installedPart = index < installedNumbers.count ? installedNumbers[index] : 0
            if savedPart == installedPart { continue }
            return .init(
                saved: saved,
                installed: installed,
                verdict: installedPart < savedPart ? .installedIsOlder : .fine)
        }
        return .init(saved: saved, installed: installed, verdict: .fine)
    }

    /// `Ableton Live 12.4.17` → `[12, 4, 17]`.
    ///
    /// Written by hand rather than with a regular expression because the shape being looked for is
    /// "the first run of digits and dots", and the strings it runs on are Live's own: `Ableton Live
    /// 12.4.17`, `Ableton Live 10.1.30`. Anything else yields `nil` and the comparison says
    /// `unknown`, which is the §4.7 rule for versions — show nothing rather than something wrong.
    static func versionNumbers(_ text: String?) -> [Int]? {
        guard let text else { return nil }
        var token = ""
        for character in text {
            if character.isNumber || (character == "." && !token.isEmpty) {
                token.append(character)
            } else if !token.isEmpty {
                break
            }
        }
        let parts = token.split(separator: ".").map(String.init)
        let numbers = parts.compactMap { Int($0) }
        guard !numbers.isEmpty, numbers.count == parts.count else { return nil }
        return numbers
    }
}
