import Foundation
import Testing
@testable import ShelfCore

@Suite("Afterwards: Bin or keep")
struct ArchiveBinVerdictTests {
    private func copy(
        _ id: Int64,
        _ name: String,
        _ state: ArchiveAfterwards.CopyState,
        kind: DestinationKind = .external
    ) -> ArchiveAfterwards.CopyStatus {
        ArchiveAfterwards.CopyStatus(
            destinationID: id, destinationName: name, kind: kind, state: state)
    }

    /// DESIGN.md §6.5: the original moves "once all copies are verified".
    @Test func everyCopyVerifiedPermitsTheMove() {
        let verdict = ArchiveAfterwards.binVerdict(
            choice: .moveToBin,
            copies: [copy(1, "T7", .verified), copy(2, "NAS", .verified, kind: .network)])
        #expect(verdict == .move)
        #expect(verdict.movesOriginalToBin)
    }

    @Test func keepingTheOriginalIgnoresTheCopiesEntirely() {
        let verdict = ArchiveAfterwards.binVerdict(
            choice: .keep,
            copies: [copy(1, "T7", .failed)])
        #expect(verdict == .keepingOriginal)
        #expect(!verdict.movesOriginalToBin)
    }

    /// The case the whole verdict exists for: one destination still uploading must hold the move.
    @Test func oneSyncingCopyBlocksTheMove() {
        let syncing = copy(2, "Cloud folder", .syncing, kind: .cloud)
        let verdict = ArchiveAfterwards.binVerdict(
            choice: .moveToBin,
            copies: [copy(1, "T7", .verified), syncing])

        #expect(verdict == .waiting(blockers: [syncing]))
        #expect(!verdict.movesOriginalToBin)
        #expect(verdict.blockers.map(\.destinationName) == ["Cloud folder"])
    }

    @Test func pendingAndCopyingBlockTheMoveToo() {
        for state in [ArchiveAfterwards.CopyState.pending, .copying] {
            let verdict = ArchiveAfterwards.binVerdict(
                choice: .moveToBin, copies: [copy(1, "T7", state)])
            #expect(!verdict.movesOriginalToBin, "\(state) should block")
        }
    }

    /// Kept apart from `waiting` because waiting resolves itself and a failure does not.
    @Test func aFailedCopyIsItsOwnVerdict() {
        let failed = copy(2, "NAS", .failed, kind: .network)
        let verdict = ArchiveAfterwards.binVerdict(
            choice: .moveToBin, copies: [copy(1, "T7", .verified), failed])
        #expect(verdict == .failedCopies([failed]))
    }

    @Test func aFailureOutranksSomethingStillSyncing() {
        let verdict = ArchiveAfterwards.binVerdict(
            choice: .moveToBin,
            copies: [copy(1, "Cloud", .syncing, kind: .cloud), copy(2, "NAS", .failed)])
        if case .failedCopies = verdict {} else {
            Issue.record("a failure should outrank a syncing copy, got \(verdict)")
        }
    }

    /// "All zero copies verified" is exactly the arithmetic that would bin a project whose
    /// archive never left this Mac.
    @Test func noCopiesAtAllIsNeverAMove() {
        let verdict = ArchiveAfterwards.binVerdict(choice: .moveToBin, copies: [])
        #expect(verdict == .noCopiesRecorded)
        #expect(!verdict.movesOriginalToBin)
    }

    // MARK: - The override

    /// A syncing copy has already been read back and hashed here; what is unknown is a transfer
    /// Shelf is not allowed to watch (principle 6). So the user may accept it — and only it.
    @Test func theUserMayAcceptCopiesThatHaveLandedLocally() {
        let verdict = ArchiveAfterwards.binVerdict(
            choice: .moveToBin,
            copies: [copy(1, "T7", .verified), copy(2, "Cloud", .syncing, kind: .cloud)],
            override: .userAcceptedSyncingCopies(at: Date(timeIntervalSince1970: 1)))
        #expect(verdict == .move)
    }

    @Test func theOverrideCannotRescueACopyThatHasNotLandedYet() {
        for state in [ArchiveAfterwards.CopyState.pending, .copying] {
            let verdict = ArchiveAfterwards.binVerdict(
                choice: .moveToBin,
                copies: [copy(1, "T7", state)],
                override: .userAcceptedSyncingCopies(at: Date(timeIntervalSince1970: 1)))
            #expect(!verdict.movesOriginalToBin, "\(state) must not be overridable")
        }
    }

    @Test func theOverrideCannotRescueAFailure() {
        let verdict = ArchiveAfterwards.binVerdict(
            choice: .moveToBin,
            copies: [copy(1, "NAS", .failed)],
            override: .userAcceptedSyncingCopies(at: Date(timeIntervalSince1970: 1)))
        if case .failedCopies = verdict {} else {
            Issue.record("a failure must never be overridable, got \(verdict)")
        }
    }

    @Test func stateLabelsAreTheOnesTheBadgeShows() {
        #expect(ArchiveAfterwards.CopyState.verified.label == "Verified")
        #expect(ArchiveAfterwards.CopyState.syncing.label == "Syncing")
        #expect(ArchiveAfterwards.CopyState.verified.isVerified)
        #expect(!ArchiveAfterwards.CopyState.syncing.isVerified)
        #expect(ArchiveAfterwards.CopyState.syncing.hasLandedLocally)
        #expect(!ArchiveAfterwards.CopyState.copying.hasLandedLocally)
    }
}

/// GitHub #38. `ScanStatements.upsertProject` conflicts on `folder_path` and deliberately does not
/// reset `status` or `archived`, so an archived project whose folder is in the Bin must stop
/// claiming that path — or the next project exported there merges into its row.
@Suite("What folder_path holds after the Bin move")
struct RetiredFolderPathTests {
    @Test func aRetiredPathIsRecognisableAndCarriesTheProjectID() {
        let path = ArchiveAfterwards.retiredFolderPath(projectID: 42)
        #expect(path.hasPrefix(ArchiveAfterwards.retiredFolderPathPrefix))
        #expect(ArchiveAfterwards.isRetiredFolderPath(path))
        #expect(ArchiveAfterwards.retiredProjectID(forFolderPath: path) == 42)
    }

    @Test func twoRetiredProjectsNeverCollide() {
        let first = ArchiveAfterwards.retiredFolderPath(projectID: 1)
        let second = ArchiveAfterwards.retiredFolderPath(projectID: 2)
        #expect(first != second)
    }

    /// The sentinel must not look like a real folder, or the scan's unique index would let a real
    /// project at that path collide with it.
    @Test func aRealFolderPathIsNotMistakenForARetiredOne() {
        for path in [
            "/Users/x/Music/Ableton/Night Bus Home",
            "/",
            "",
            "shelf-archived",
            "/Volumes/T7/shelf-archived:1",
        ] {
            #expect(!ArchiveAfterwards.isRetiredFolderPath(path), "mistook \(path)")
            #expect(ArchiveAfterwards.retiredProjectID(forFolderPath: path) == nil)
        }
    }

    @Test func aRetiredPathIsNotAnAbsolutePathAtAll() {
        // So nothing can ever open, scan, or write to it by accident.
        #expect(!ArchiveAfterwards.retiredFolderPath(projectID: 7).hasPrefix("/"))
    }
}

@Suite("Afterwards: listening copies")
struct ListeningCopyPlanTests {
    @Test func theFolderNameIsStableAndUnderApplicationSupport() {
        #expect(ArchiveAfterwards.listeningCopiesFolderName == "listening")
    }

    private let folder = URL(fileURLWithPath: "/support/Shelf/listening", isDirectory: true)

    private func bounce(_ id: Int64, _ path: String, hash: String?) -> BounceRecord {
        BounceRecord(id: id, projectID: 9, path: path, hash: hash, duration: 180)
    }

    /// §6.5 keeps one listening copy per bounce. The encoder is AVFoundation and lives outside
    /// ShelfCore, so what is testable here is the plan.
    @Test func everyBounceWithAHashGetsExactlyOneCopy() {
        let plan = ArchiveAfterwards.listeningCopyPlan(
            bounces: [
                bounce(1, "/p/Bounces/mix v1.wav", hash: String(repeating: "a", count: 64)),
                bounce(2, "/p/Bounces/mix v2.wav", hash: String(repeating: "b", count: 64)),
            ],
            folder: folder)

        #expect(plan.copies.count == 2)
        #expect(Set(plan.copies.map(\.id)).count == 2)
        #expect(plan.copies.allSatisfy { $0.format == .default })
    }

    @Test func noBouncesMeansNoCopiesRatherThanAnError() {
        let plan = ArchiveAfterwards.listeningCopyPlan(
            bounces: [], format: .original, folder: folder)
        #expect(plan.copies.isEmpty)
    }

    /// Content-addressed names, so two bounces whose files share a name do not collide — and two
    /// bounces with identical audio deliberately do.
    @Test func namesFollowTheContentHashNotTheFileName() {
        let distinct = ArchiveAfterwards.listeningCopyPlan(
            bounces: [
                bounce(1, "/p/A/mix.wav", hash: String(repeating: "a", count: 64)),
                bounce(2, "/p/B/mix.wav", hash: String(repeating: "b", count: 64)),
            ],
            folder: folder)
        #expect(Set(distinct.copies.map(\.fileName)).count == 2)

        let identical = ArchiveAfterwards.listeningCopyPlan(
            bounces: [
                bounce(1, "/p/A/mix.wav", hash: String(repeating: "c", count: 64)),
                bounce(2, "/p/B/copy of mix.wav", hash: String(repeating: "c", count: 64)),
            ],
            folder: folder)
        #expect(Set(identical.copies.map(\.fileName)).count == 1)
    }

    /// A bounce the analysis pass has not reached yet has no hash, so there is no name to write
    /// under. It is skipped and said so, not silently dropped.
    @Test func aBounceWithNoHashIsSkippedWithAReason() {
        let plan = ArchiveAfterwards.listeningCopyPlan(
            bounces: [bounce(1, "/p/Bounces/mix.wav", hash: nil)],
            folder: folder)
        #expect(plan.copies.isEmpty)
        #expect(plan.skipped.map(\.reason) == [.noContentHash])
    }

    @Test func theBitRateTravelsWithTheFormatSoChangingItChangesTheFile() {
        let at256 = ArchiveAfterwards.listeningCopyPlan(
            bounces: [bounce(1, "/p/mix.wav", hash: String(repeating: "a", count: 64))],
            format: .compressed(kilobitsPerSecond: 256),
            folder: folder)
        let at128 = ArchiveAfterwards.listeningCopyPlan(
            bounces: [bounce(1, "/p/mix.wav", hash: String(repeating: "a", count: 64))],
            format: .compressed(kilobitsPerSecond: 128),
            folder: folder)
        #expect(at256.copies[0].fileName != at128.copies[0].fileName)
    }

    @Test func theDefaultIsAAC256AsTheSpecSays() {
        #expect(ArchiveAfterwards.ListeningFormat.default
            == .compressed(kilobitsPerSecond: 256))
        #expect(ArchiveAfterwards.ListeningFormat.default.label == "AAC 256 kbps")
    }
}
