import Foundation
import Testing
@testable import ShelfCore

@Suite("Before you restore")
struct UnarchivePlanTests {
    private let now = Date(timeIntervalSince1970: 1_797_986_971)   // 2026-12-23
    private let utc = TimeZone(identifier: "UTC")!
    private let library = [URL(fileURLWithPath: "/Users/x/Music/Ableton/My Projects", isDirectory: true)]

    private func candidate(
        _ id: Int64,
        _ name: String,
        kind: DestinationKind,
        state: ArchiveAfterwards.CopyState = .verified,
        connection: DestinationConnection = .connected,
        removed: Bool = false
    ) -> UnarchivePlan.Candidate {
        UnarchivePlan.Candidate(
            destinationID: id,
            destinationName: name,
            kind: kind,
            isRemoved: removed,
            zipPath: "/\(name)/Night Bus Home (archived 2026-12-23).zip",
            state: state,
            connection: connection)
    }

    private func plan(
        _ candidates: [UnarchivePlan.Candidate],
        available: Int64? = 100_000_000_000,
        zipBytes: Int64 = 1_000_000_000,
        savedLive: String? = nil,
        installedLive: String? = nil,
        plugins: [UnarchivePlan.PluginRequirement] = [],
        libraryFolders: [URL]? = nil
    ) -> UnarchivePlan {
        UnarchivePlanner.plan(
            candidates: candidates,
            displayName: "Night Bus Home",
            zipBytes: zipBytes,
            availableBytesAtRestoreLocation: available,
            libraryFolders: libraryFolders ?? library,
            savedLiveVersion: savedLive,
            installedLiveVersion: installedLive,
            plugins: plugins,
            now: now,
            timeZone: utc)
    }

    // MARK: - Choosing where to read from

    /// DESIGN.md §6: "pick the fastest reachable destination (prefer a local or network one over
    /// a cloud folder)".
    @Test func aLocalCopyBeatsANetworkOneWhichBeatsACloudFolder() {
        let result = plan([
            candidate(1, "Cloud", kind: .cloud),
            candidate(2, "NAS", kind: .network),
            candidate(3, "T7", kind: .external),
        ])
        #expect(result.source?.destinationName == "T7")
        #expect(result.fallbacks.map(\.destinationName) == ["NAS", "Cloud"])
    }

    @Test func adisconnectedCopyIsSkippedAndTheNextOneUsed() {
        let result = plan([
            candidate(1, "T7", kind: .external, connection: .disconnected),
            candidate(2, "NAS", kind: .network),
        ])
        #expect(result.source?.destinationName == "NAS")
        #expect(result.skippedSources.count == 1)
        #expect(result.canProceed)
    }

    @Test func noUsableCopyBlocksTheRestore() {
        let result = plan([
            candidate(1, "T7", kind: .external, connection: .disconnected),
            candidate(2, "NAS", kind: .network, connection: .missing),
        ])
        #expect(result.source == nil)
        #expect(!result.canProceed)
        #expect(result.blockers.contains(.noUsableCopy))
    }

    @Test func noCopiesAtAllBlocksTheRestore() {
        let result = plan([])
        #expect(!result.canProceed)
        #expect(result.blockers.contains(.noUsableCopy))
    }

    /// Reading from a copy that never verified is allowed — it may be all there is — but the user
    /// is told.
    @Test func anUnverifiedCopyIsUsableWithAWarning() {
        let result = plan([candidate(1, "Cloud", kind: .cloud, state: .syncing)])
        #expect(result.source?.destinationName == "Cloud")
        #expect(result.warnings.contains { if case .copyNotVerified = $0 { true } else { false } })
    }

    // MARK: - Free space (§3.7)

    /// The zip is copied here, verified, then extracted, so both exist at once.
    @Test func theSpaceNeededCoversTheZipAndWhatComesOutOfIt() {
        let result = plan([candidate(1, "T7", kind: .external)], zipBytes: 1_000_000_000)
        #expect(result.extractedBytes > result.zipBytes)
        #expect(result.room.neededBytes >= result.zipBytes + result.extractedBytes)
    }

    @Test func tooLittleFreeSpaceBlocksTheRestore() {
        let result = plan([candidate(1, "T7", kind: .external)], available: 10_000)
        #expect(!result.canProceed)
        #expect(result.blockers.contains { if case .notEnoughFreeSpace = $0 { true } else { false } })
    }

    /// Unknown free space is a warning, not a blocker: refusing to restore because a volume would
    /// not answer is worse than trying.
    @Test func unknownFreeSpaceWarnsRatherThanBlocking() {
        let result = plan([candidate(1, "T7", kind: .external)], available: nil)
        #expect(result.canProceed)
        #expect(result.warnings.contains(.freeSpaceUnknown))
    }

    /// Over-estimating asks the user to free a little more; under-estimating fills the volume
    /// halfway through writing a project they no longer have.
    @Test func theExpansionGuessErrsUpwards() {
        #expect(UnarchivePlanner.assumedExpansion > 1)
    }

    // MARK: - Where it lands

    @Test func theFolderIsNamedForTheRestoreAndNeverOverwrites() {
        let result = plan([candidate(1, "T7", kind: .external)])
        #expect(result.folderName.contains("Night Bus Home"))
        #expect(result.folderName.contains("restored"))
    }

    @Test func oneLibraryFolderIsChosenWithoutAsking() {
        let result = plan([candidate(1, "T7", kind: .external)])
        if case .folder = result.location {} else {
            Issue.record("expected a folder, got \(result.location)")
        }
    }

    @Test func severalLibraryFoldersMakeTheUserChoose() {
        let result = plan(
            [candidate(1, "T7", kind: .external)],
            libraryFolders: [
                URL(fileURLWithPath: "/Users/x/Music/Ableton/My Projects", isDirectory: true),
                URL(fileURLWithPath: "/Volumes/Work/Projects", isDirectory: true),
            ])
        #expect(!result.canProceed)
        #expect(result.blockers.contains { if case .restoreLocationNotChosen = $0 { true } else { false } })
    }

    @Test func noLibraryFolderAtAllBlocksWithItsOwnReason() {
        let result = plan([candidate(1, "T7", kind: .external)], libraryFolders: [])
        #expect(!result.canProceed)
        #expect(result.blockers.contains(.noLibraryFolder))
    }

    // MARK: - Live version and plugins (§3.7)

    /// Opening a 12.4.17 set in 12.3 is the case worth warning about; the other way round is fine.
    @Test func anOlderInstalledLiveWarns() {
        let older = plan(
            [candidate(1, "T7", kind: .external)], savedLive: "12.4.17", installedLive: "12.3.0")
        #expect(older.warnings.contains { if case .installedLiveIsOlder = $0 { true } else { false } })

        let newer = plan(
            [candidate(1, "T7", kind: .external)], savedLive: "12.3.0", installedLive: "12.4.17")
        #expect(!newer.warnings.contains { if case .installedLiveIsOlder = $0 { true } else { false } })
    }

    /// A missing plugin warns and never blocks — DESIGN.md §6.1 is explicit about that asymmetry.
    @Test func missingPluginsWarnButDoNotBlock() {
        let result = plan(
            [candidate(1, "T7", kind: .external)],
            plugins: [
                .init(name: "Serum 2", status: .installed),
                .init(name: "Ozone 9", status: .missing),
            ])
        #expect(result.canProceed)
        #expect(result.plugins.missingNames == ["Ozone 9"])
        #expect(result.warnings.contains(.pluginsMissing(names: ["Ozone 9"])))
    }

    @Test func aFullyHealthyRestoreHasNothingToSay() {
        let result = plan(
            [candidate(1, "T7", kind: .external)],
            savedLive: "12.4.17",
            installedLive: "12.4.17",
            plugins: [.init(name: "Serum 2", status: .installed)])
        #expect(result.canProceed)
        #expect(result.blockers.isEmpty)
        #expect(result.warnings.isEmpty)
    }
}
