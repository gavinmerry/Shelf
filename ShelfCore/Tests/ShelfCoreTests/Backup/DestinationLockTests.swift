import Foundation
import Testing

@testable import ShelfCore

/// Two runs and a dead one, all played out against a real folder — the lock *is* a file, so there
/// is nothing to assert about it that does not involve one.
@Suite("The destination write lock")
struct DestinationLockTests {
    private let noon = Date(timeIntervalSince1970: 1_797_986_971)

    private func withDestination<T>(_ body: (URL) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager().createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager().removeItem(at: root) }
        return try body(root)
    }

    private func owner(_ processID: Int32, host: String = "this-mac") -> DestinationLock.Owner {
        DestinationLock.Owner(processID: processID, host: host, processName: "Shelf")
    }

    /// The probe `ShelfPlatform` will eventually implement, stubbed to one answer.
    private func probe(alive: Bool) -> DestinationLock.LivenessProbe {
        { _ in alive }
    }

    private func thrownError(_ body: () throws -> Void) -> DestinationLockError? {
        do {
            try body()
            return nil
        } catch let error as DestinationLockError {
            return error
        } catch {
            return nil
        }
    }

    // MARK: - Taking it and giving it back

    @Test func aClaimWritesTheLockFileAndReleasingRemovesIt() throws {
        try withDestination { destination in
            let lock = DestinationLock(destination: destination, owner: owner(101))

            let claim = try lock.acquire(purpose: .prune, now: noon)

            #expect(FileManager().fileExists(atPath: lock.url.path))
            let holder = try #require(try lock.holder())
            #expect(holder.processID == 101)
            #expect(holder.purpose == "prune")
            #expect(holder.acquiredAt == noon)
            #expect(holder.token == claim.holder.token)

            #expect(lock.release(claim))
            #expect(try lock.holder() == nil)
            // And the destination is free again.
            #expect(throws: Never.self) { _ = try lock.acquire(purpose: .snapshot, now: noon) }
        }
    }

    @Test func theLockLivesInTheOneFolderShelfCreates() throws {
        try withDestination { destination in
            let lock = DestinationLock(destination: destination, owner: owner(101))
            #expect(lock.url.lastPathComponent == "write.lock")
            #expect(lock.url.deletingLastPathComponent().lastPathComponent == "Shelf Backups")
        }
    }

    // MARK: - Contention

    @Test func aSecondRunIsTurnedAwayWhileTheFirstHoldsIt() throws {
        try withDestination { destination in
            let first = DestinationLock(destination: destination, owner: owner(101))
            let second = DestinationLock(destination: destination, owner: owner(202))
            _ = try first.acquire(purpose: .snapshot, now: noon)

            let error = thrownError { _ = try second.acquire(purpose: .prune, now: noon) }

            guard let error, case .alreadyHeld(_, let holder) = error else {
                Issue.record("expected alreadyHeld, got \(String(describing: error))")
                return
            }
            #expect(holder.processID == 101)
            #expect(holder.purpose == "snapshot")
        }
    }

    /// A crashed run leaves its lock behind. Someone has to be able to clear it, and only a
    /// liveness probe can say that it is safe to.
    @Test func aLockWhoseOwnerIsGoneIsBroken() throws {
        try withDestination { destination in
            let crashed = DestinationLock(destination: destination, owner: owner(101))
            _ = try crashed.acquire(purpose: .snapshot, now: noon)

            let next = DestinationLock(
                destination: destination, owner: owner(202), isRunning: probe(alive: false))
            _ = try next.acquire(purpose: .prune, now: noon.addingTimeInterval(3600))

            let holder = try #require(try next.holder())
            #expect(holder.processID == 202)
            #expect(holder.purpose == "prune")
        }
    }

    /// A pid is meaningless on the Mac that did not mint it, and a destination can be a share two
    /// Macs back up to.
    @Test func aLockFromAnotherHostIsNotBrokenEvenWhenTheProbeSaysDead() throws {
        try withDestination { destination in
            let elsewhere = DestinationLock(
                destination: destination, owner: owner(101, host: "studio-mac"))
            _ = try elsewhere.acquire(purpose: .snapshot, now: noon)

            let here = DestinationLock(
                destination: destination,
                owner: owner(101, host: "laptop"),
                isRunning: probe(alive: false))

            let error = thrownError { _ = try here.acquire(purpose: .prune, now: noon) }
            guard let error, case .alreadyHeld(_, let holder) = error else {
                Issue.record("expected alreadyHeld, got \(String(describing: error))")
                return
            }
            #expect(holder.host == "studio-mac")
        }
    }

    /// Breaking our own lock would let two prunes inside one process run at once — the precise
    /// thing the lock exists to prevent — so a probe that says "that pid is gone" about *us* is
    /// not believed.
    @Test func aLockFromThisProcessIsNeverBroken() throws {
        try withDestination { destination in
            let lock = DestinationLock(
                destination: destination, owner: owner(101), isRunning: probe(alive: false))
            _ = try lock.acquire(purpose: .prune, now: noon)

            #expect(throws: DestinationLockError.self) {
                _ = try lock.acquire(purpose: .prune, now: noon)
            }
        }
    }

    /// A truncated or foreign lock file names an owner nobody can reason about. Refusing to prune
    /// costs disk; pruning against an unknown writer costs data.
    @Test func aLockFileThatWillNotParseIsHeldNotBroken() throws {
        try withDestination { destination in
            let lock = DestinationLock(
                destination: destination, owner: owner(101), isRunning: probe(alive: false))
            try FileManager().createDirectory(
                at: lock.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(#"{"token":"half-writ"#.utf8).write(to: lock.url)

            #expect(thrownError { _ = try lock.acquire(purpose: .prune, now: noon) }
                == DestinationLockError.unreadable(path: lock.url.path))
            #expect(throws: DestinationLockError.unreadable(path: lock.url.path)) {
                _ = try lock.holder()
            }
            // Still there: nothing deleted it on the way past.
            #expect(FileManager().fileExists(atPath: lock.url.path))
        }
    }

    /// The reason a claim carries a token. The crashed run's `defer` still fires if the process
    /// comes back, and it must not delete the lock the breaker is now working under.
    @Test func releasingAStaleClaimLeavesTheNewOwnersLockAlone() throws {
        try withDestination { destination in
            let first = DestinationLock(destination: destination, owner: owner(101))
            let staleClaim = try first.acquire(purpose: .snapshot, now: noon)

            let breaker = DestinationLock(
                destination: destination, owner: owner(202), isRunning: probe(alive: false))
            _ = try breaker.acquire(purpose: .prune, now: noon)

            #expect(!first.release(staleClaim))
            #expect(try breaker.holder()?.processID == 202)
        }
    }

    // MARK: - Scope

    private struct Boom: Error {}

    @Test func withLockReleasesEvenWhenTheBodyThrows() throws {
        try withDestination { destination in
            let lock = DestinationLock(destination: destination, owner: owner(101))

            #expect(throws: Boom.self) {
                try lock.withLock(purpose: .prune, now: noon) { throw Boom() }
            }
            let afterwards = try lock.holder()
            #expect(afterwards == nil)
        }
    }

    @Test func theBodyRunsWithTheLockHeld() throws {
        try withDestination { destination in
            let lock = DestinationLock(destination: destination, owner: owner(101))

            let held = try lock.withLock(purpose: .prune, now: noon) {
                try lock.holder()?.purpose
            }

            #expect(held == "prune")
            #expect(try lock.holder() == nil)
        }
    }

    /// Principle 2's other edge: an unmounted drive is an empty mount point, and creating
    /// `Shelf Backups/` inside one leaves a folder that looks like a destination and is not.
    @Test func lockingAnUnmountedDestinationCreatesNothing() throws {
        try withDestination { destination in
            let missing = destination.appendingPathComponent("T7", isDirectory: true)
            let lock = DestinationLock(destination: missing, owner: owner(101))

            #expect(thrownError { _ = try lock.acquire(purpose: .prune, now: noon) }
                == DestinationLockError.destinationUnreachable(path: missing.path))
            #expect(!FileManager().fileExists(atPath: missing.path))
        }
    }
}
