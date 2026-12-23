import Foundation
import Testing
@testable import ShelfCore

/// Every state a destination card can show, from synthesised probes: no disk, no drive to unplug.
@Suite("A destination's connection state and free space")
struct DestinationStatusTests {
    private let probedAt = Date(timeIntervalSince1970: 1_700_000_000)
    private let destinationPath = "/Volumes/Studio T7/Shelf"

    private func record(
        path: String? = nil,
        kind: DestinationKind = .external
    ) -> DestinationRecord {
        DestinationRecord(
            id: 7,
            kind: kind,
            name: "Studio T7",
            path: path ?? destinationPath,
            addedAt: probedAt)
    }

    /// A folder Shelf can write into, on a mounted volume, with capacity reported.
    private func healthyProbe(path: String? = nil) -> DestinationProbe {
        DestinationProbe(
            path: path ?? destinationPath,
            folderExists: true,
            isDirectory: true,
            isWritable: true,
            volumeIsMounted: true,
            volumePath: "/Volumes/Studio T7",
            volumeName: "Studio T7",
            volumeIsRemovable: true,
            volumeIsLocal: true,
            totalCapacityBytes: 1_000_000_000_000,
            availableCapacityBytes: 618_000_000_000,
            probedAt: probedAt)
    }

    // MARK: - Classification

    @Test func aWritableFolderOnAMountedVolumeIsConnected() {
        let connection = DestinationStatusRules.classify(record: record(), probe: healthyProbe())
        #expect(connection == .connected)
        #expect(connection.isReady)
        #expect(!connection.needsAttention)
        #expect(connection.label == "Connected")
    }

    /// The acceptance case from GitHub #19, and principle 7: a drive that is simply elsewhere is
    /// not an error and must not be coloured like one.
    @Test func anUnpluggedDriveIsDisconnectedAndNotAnAlarm() {
        let connection = DestinationStatusRules.classify(
            record: record(),
            probe: .unmounted(path: destinationPath, probedAt: probedAt))
        #expect(connection == .disconnected)
        #expect(!connection.isReady)
        #expect(!connection.needsAttention)
    }

    /// A dead share stays in the mount table, so "mounted" alone would call it connected and the
    /// card would promise a backup that cannot run.
    @Test func aMountThatDoesNotAnswerIsDisconnectedRatherThanMissing() {
        let probe = DestinationProbe.unresponsive(
            path: destinationPath,
            volumePath: "/Volumes/Studio T7",
            probedAt: probedAt)
        #expect(DestinationStatusRules.classify(record: record(), probe: probe) == .disconnected)
        #expect(DestinationStatusRules.status(record: record(), probe: probe).isUnresponsive)
    }

    @Test func aFolderGoneFromAMountedVolumeIsMissing() {
        var probe = healthyProbe()
        probe.folderExists = false
        probe.isDirectory = false
        probe.isWritable = false

        let connection = DestinationStatusRules.classify(record: record(), probe: probe)
        #expect(connection == .missing)
        #expect(connection.needsAttention)
    }

    /// Someone pointed Shelf at a file, or replaced the folder with one. The store would try to
    /// create `Shelf Backups/` inside it and fail per object, so say it on the card instead.
    @Test func aFileWhereTheFolderShouldBeIsMissing() {
        var probe = healthyProbe()
        probe.isDirectory = false
        #expect(DestinationStatusRules.classify(record: record(), probe: probe) == .missing)
    }

    /// The acceptance case from GitHub #19: read-only is not connected.
    @Test func aReadOnlyFolderIsReadOnlyRatherThanConnected() {
        var probe = healthyProbe()
        probe.isWritable = false

        let connection = DestinationStatusRules.classify(record: record(), probe: probe)
        #expect(connection == .readOnly)
        #expect(!connection.isReady)
        #expect(connection.needsAttention)
    }

    /// Principle 6: the kind is how the user filed the folder, not something Shelf detects. A card
    /// that read "connected" because of its icon would be a lie.
    @Test func nothingBranchesOnTheKind() {
        for kind in DestinationKind.allCases {
            let connected = DestinationStatusRules.classify(
                record: record(kind: kind), probe: healthyProbe())
            #expect(connected == .connected, "\(kind) connected")

            let absent = DestinationStatusRules.classify(
                record: record(kind: kind),
                probe: .unmounted(path: destinationPath, probedAt: probedAt))
            #expect(absent == .disconnected, "\(kind) disconnected")
        }
    }

    @Test func everyStateHasAWordForTheCardAndOnlyTroubleNeedsAttention() {
        for connection in DestinationConnection.allCases {
            #expect(!connection.label.isEmpty)
            #expect(!connection.label.hasSuffix("."))
        }
        #expect(DestinationConnection.allCases.filter(\.needsAttention) == [.readOnly, .missing])
        #expect(DestinationConnection.allCases.filter(\.isReady) == [.connected])
    }

    // MARK: - Probes that are about the wrong folder

    /// `DestinationStore.updatePath` can move a destination while a probe of the old folder is
    /// still in flight. Believing it would show the old drive's free space under the new path.
    @Test func aProbeOfAnotherFolderIsNotEvidenceAboutThisOne() {
        let stale = healthyProbe(path: "/Volumes/Old Drive/Shelf")
        #expect(DestinationStatusRules.classify(record: record(), probe: stale) == .disconnected)
    }

    /// The store normalises paths before it writes them; a probe carries the path as it was handed
    /// in, so the comparison has to normalise too.
    @Test func thePathsAreComparedAfterNormalisation() {
        let trailingSlash = healthyProbe(path: destinationPath + "/")
        #expect(DestinationStatusRules.classify(record: record(), probe: trailingSlash) == .connected)

        let decomposed = "/Volumes/Studio T7/Caf\u{0065}\u{0301}"
        let precomposed = "/Volumes/Studio T7/Caf\u{00E9}"
        #expect(
            DestinationStatusRules.classify(
                record: record(path: precomposed),
                probe: healthyProbe(path: decomposed)) == .connected)
    }

    // MARK: - Which mount holds a path

    @Test func theDeepestMountingVolumeWins() {
        #expect(
            DestinationStatusRules.enclosingVolumePath(
                forPath: "/Volumes/Studio T7/Shelf Backups/objects",
                mountedVolumePaths: ["/", "/Volumes/Studio T7", "/System/Volumes/Data"])
                == "/Volumes/Studio T7")
    }

    /// A share mounted inside another volume's folder still owns the paths below it.
    @Test func aMountInsideAnotherMountWins() {
        #expect(
            DestinationStatusRules.enclosingVolumePath(
                forPath: "/Volumes/Studio T7/nested/Shelf",
                mountedVolumePaths: ["/", "/Volumes/Studio T7", "/Volumes/Studio T7/nested"])
                == "/Volumes/Studio T7/nested")
    }

    @Test func aFolderInTheHomeDirectoryIsOnTheRootVolume() {
        #expect(
            DestinationStatusRules.enclosingVolumePath(
                forPath: "/Users/x/Cloud/Music Archive",
                mountedVolumePaths: ["/", "/Volumes/Studio T7"]) == "/")
    }

    /// The acceptance case from GitHub #19. Everything in `/Volumes` is a mount point, so a path
    /// under one that is not mounted is on an absent volume — not on `/`, where the empty folder
    /// the system left behind would make it read as `.missing`.
    @Test func aPathUnderAnUnmountedVolumesEntryHasNoVolume() {
        let volume = DestinationStatusRules.enclosingVolumePath(
            forPath: "/Volumes/Studio T7/Shelf",
            mountedVolumePaths: ["/", "/Volumes/Other"])
        #expect(volume == nil)
        #expect(
            DestinationStatusRules.enclosingVolumePath(
                forPath: "/Volumes/Studio T7", mountedVolumePaths: ["/"]) == nil)
    }

    /// What a plain `hasPrefix` gets wrong.
    @Test func aVolumeWhoseNameStartsWithAnothersIsNotAMatch() {
        #expect(
            DestinationStatusRules.enclosingVolumePath(
                forPath: "/Volumes/Studio T7 Spare/Shelf",
                mountedVolumePaths: ["/", "/Volumes/Studio T7", "/Volumes/Studio T7 Spare"])
                == "/Volumes/Studio T7 Spare")
    }

    @Test func anEmptyMountTableHoldsNothing() {
        #expect(
            DestinationStatusRules.enclosingVolumePath(
                forPath: "/Users/x/Backups", mountedVolumePaths: []) == nil)
    }

    // MARK: - Free space (DESIGN.md §3.7)

    @Test func anArchiveThatFitsWithRoomToSpareFits() {
        let room = DestinationStatusRules.room(forBytes: 20_000_000_000, availableBytes: 40_000_000_000)
        #expect(room.verdict == .fits)
        #expect(room.fits)
        // 5% of 20 GB is under the floor, so the floor is what applies.
        #expect(room.neededBytes == 20_000_000_000 + (1 << 30))
    }

    /// Exactly the requested bytes is not enough: the margin is the point.
    @Test func aVolumeWithExactlyTheRequestedBytesIsTooTight() {
        let room = DestinationStatusRules.room(forBytes: 8_000_000_000, availableBytes: 8_000_000_000)
        #expect(room.verdict == .tooTight)
        #expect(room.availableBytes == 8_000_000_000)
        #expect(room.neededBytes > room.requestedBytes)
    }

    @Test func oneByteOverTheNeededFigureIsEnoughAndOneByteUnderIsNot() {
        let needed = DestinationStatusRules.room(forBytes: 1_000, availableBytes: nil).neededBytes
        #expect(DestinationStatusRules.room(forBytes: 1_000, availableBytes: needed).verdict == .fits)
        #expect(DestinationStatusRules.room(forBytes: 1_000, availableBytes: needed - 1).verdict == .tooTight)
    }

    /// A share that declines to report capacity must not be read as full: refusing the restore
    /// would be worse than trying it.
    @Test func unknownCapacityIsUnknownNotFull() {
        let room = DestinationStatusRules.room(forBytes: 20_000_000_000, availableBytes: nil)
        #expect(room.verdict == .unknown)
        #expect(!room.fits)
        #expect(room.availableBytes == nil)
    }

    @Test func theMarginIsAGigabyteForSmallJobsAndProportionalForLargeOnes() {
        #expect(DestinationStatusRules.marginBytes(forBytes: 0) == 1 << 30)
        #expect(DestinationStatusRules.marginBytes(forBytes: 1_000_000) == 1 << 30)
        // 5% of 400 GB is 20 GB, well past the floor.
        #expect(DestinationStatusRules.marginBytes(forBytes: 400_000_000_000) == 20_000_000_000)
    }

    @Test func aNegativeRequestIsTreatedAsNothingToWrite() {
        let room = DestinationStatusRules.room(forBytes: -5, availableBytes: 2 << 30)
        #expect(room.requestedBytes == 0)
        #expect(room.verdict == .fits)
    }

    // MARK: - The card's numbers

    @Test func theCardsUsedBytesAndBarComeFromTheVolumesOwnFigures() {
        let status = DestinationStatusRules.status(record: record(), probe: healthyProbe())
        #expect(status.destinationID == 7)
        #expect(status.usedBytes == 382_000_000_000)
        #expect(status.fractionUsed == 0.382)
        #expect(status.room(forBytes: 100_000_000_000).fits)
    }

    /// The available figure counts purgeable space, so on a nearly empty volume it can exceed the
    /// total and the subtraction would otherwise go negative.
    @Test func purgeableSpaceNeverDrivesTheBarBelowZero() {
        var probe = healthyProbe()
        probe.totalCapacityBytes = 500_000_000_000
        probe.availableCapacityBytes = 510_000_000_000
        let status = DestinationStatusRules.status(record: record(), probe: probe)
        #expect(status.usedBytes == 0)
        #expect(status.fractionUsed == 0)
    }

    @Test func aDisconnectedDestinationReportsNoNumbersAtAll() {
        let status = DestinationStatusRules.status(
            record: record(),
            probe: .unmounted(path: destinationPath, probedAt: probedAt))
        #expect(status.usedBytes == nil)
        #expect(status.fractionUsed == nil)
        #expect(status.room(forBytes: 1).verdict == .unknown)
        #expect(status.probe.probedAt == probedAt)
    }

    /// Space is a separate question from permission: the archive step checks both.
    @Test func aReadOnlyDestinationCanStillAnswerWhetherTheBytesWouldFit() {
        var probe = healthyProbe()
        probe.isWritable = false
        let status = DestinationStatusRules.status(record: record(), probe: probe)
        #expect(status.connection == .readOnly)
        #expect(status.room(forBytes: 10_000_000_000).fits)
    }
}
