import Foundation
import Testing
@testable import ShelfCore

@Suite("The content-addressed object store")
struct ObjectStoreTests {
    // MARK: - Scratch tree

    private func withDestination<T>(_ body: (URL) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-objects-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        return try body(root)
    }

    private func makeFile(_ root: URL, _ name: String, _ contents: String) throws -> (URL, String) {
        let url = root.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return (url, FileHash.sha256Hex(Data(contents.utf8)))
    }

    // MARK: - Writing

    @Test func anObjectLandsAtItsShardedPath() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let (source, hash) = try makeFile(root, "a.wav", "hello world")

            let result = try store.put(contentsOf: source, expecting: hash)

            #expect(result.wrote)
            #expect(result.sha256 == hash)
            #expect(result.size == 11)
            let landed = try store.objectFile(for: hash)
            #expect(landed.deletingLastPathComponent().lastPathComponent == String(hash.prefix(2)))
            #expect(try Data(contentsOf: landed) == Data("hello world".utf8))
            #expect(try store.contains(hash))
        }
    }

    /// The dedup that makes 40 snapshots of a project cost little more than one (DESIGN.md §3.3).
    @Test func puttingTheSameBytesTwiceWritesOnce() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let (source, hash) = try makeFile(root, "a.wav", "same bytes")

            #expect(try store.put(contentsOf: source, expecting: hash).wrote)
            let second = try store.put(contentsOf: source, expecting: hash)
            #expect(!second.wrote)
            #expect(try store.allObjects() == [hash])
        }
    }

    @Test func twoDifferentFilesAreTwoObjects() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let (one, hashOne) = try makeFile(root, "a.wav", "one")
            let (two, hashTwo) = try makeFile(root, "b.wav", "two")

            try store.put(contentsOf: one, expecting: hashOne)
            try store.put(contentsOf: two, expecting: hashTwo)

            #expect(try store.allObjects() == [hashOne, hashTwo])
        }
    }

    // MARK: - Verification (principle 4)

    /// This is the test the injected copier exists for. Without a seam that can corrupt the bytes
    /// after the write and before the rename, deleting the read-back verification would leave
    /// every other test in this file green.
    @Test func aFlippedByteInFlightIsCaughtAndNothingIsKept() throws {
        try withDestination { root in
            let corrupting: ObjectStore.Copier = { _, destination in
                try Data("corrupted".utf8).write(to: destination)
                return 9
            }
            let store = ObjectStore(destination: root, copyBytes: corrupting)
            let (source, hash) = try makeFile(root, "a.wav", "the real bytes")

            #expect(throws: ObjectStoreError.self) {
                try store.put(contentsOf: source, expecting: hash)
            }

            #expect(try !store.contains(hash))
            #expect(try store.allObjects().isEmpty)
        }
    }

    @Test func theVerificationFailureNamesBothHashes() throws {
        try withDestination { root in
            let corrupting: ObjectStore.Copier = { _, destination in
                try Data("nope".utf8).write(to: destination)
                return 4
            }
            let store = ObjectStore(destination: root, copyBytes: corrupting)
            let (source, hash) = try makeFile(root, "a.wav", "real")

            do {
                try store.put(contentsOf: source, expecting: hash)
                Issue.record("expected a verification failure")
            } catch let error as ObjectStoreError {
                guard case .verificationFailed(let expected, let actual) = error else {
                    Issue.record("wrong error: \(error)")
                    return
                }
                #expect(expected == hash)
                #expect(actual == FileHash.sha256Hex(Data("nope".utf8)))
            }
        }
    }

    /// An interrupted copy must leave nothing a later run could mistake for a complete object.
    @Test func aThrowingCopyLeavesNoTemporaryFileBehind() throws {
        try withDestination { root in
            struct Boom: Error {}
            let failing: ObjectStore.Copier = { _, destination in
                try Data("partial".utf8).write(to: destination)
                throw Boom()
            }
            let store = ObjectStore(destination: root, copyBytes: failing)
            let (source, hash) = try makeFile(root, "a.wav", "whole")

            #expect(throws: Boom.self) { try store.put(contentsOf: source, expecting: hash) }

            let shard = store.objectsFolder.appendingPathComponent(String(hash.prefix(2)))
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: shard.path)) ?? []
            #expect(leftovers.isEmpty, "left behind: \(leftovers)")
        }
    }

    @Test func verifyCatchesAnObjectThatRottedInPlace() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let (source, hash) = try makeFile(root, "a.wav", "sound bytes")
            try store.put(contentsOf: source, expecting: hash)
            #expect(try store.verify(sha256: hash))

            try Data("rotted".utf8).write(to: try store.objectFile(for: hash))
            #expect(try !store.verify(sha256: hash))
        }
    }

    // MARK: - Reading back

    @Test func copyingOutReproducesTheBytes() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let (source, hash) = try makeFile(root, "a.wav", "restore me")
            try store.put(contentsOf: source, expecting: hash)

            let target = root.appendingPathComponent("out/restored.wav")
            try store.copyOut(sha256: hash, to: target)

            #expect(try Data(contentsOf: target) == Data("restore me".utf8))
        }
    }

    @Test func copyingOutACorruptObjectThrowsRatherThanWritingIt() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let (source, hash) = try makeFile(root, "a.wav", "good")
            try store.put(contentsOf: source, expecting: hash)
            try Data("bad".utf8).write(to: try store.objectFile(for: hash))

            let target = root.appendingPathComponent("out/restored.wav")
            #expect(throws: ObjectStoreError.self) {
                try store.copyOut(sha256: hash, to: target)
            }
            #expect(!FileManager.default.fileExists(atPath: target.path))
        }
    }

    @Test func copyingOutSomethingThatIsNotThereSaysSo() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let hash = FileHash.sha256Hex(Data("absent".utf8))
            #expect(throws: ObjectStoreError.objectMissing(sha256: hash)) {
                try store.copyOut(sha256: hash, to: root.appendingPathComponent("x"))
            }
        }
    }

    // MARK: - Hygiene

    @Test func aMistypedHashIsRefusedRatherThanAddressingSomething() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            #expect(throws: ObjectStoreError.notASHA256("../../etc/passwd")) {
                try store.objectFile(for: "../../etc/passwd")
            }
        }
    }

    /// A Finder window leaves `.DS_Store` on an external drive; the pruner must not read it as an
    /// object and try to delete something.
    @Test func listingIgnoresFilesThatAreNotObjects() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let (source, hash) = try makeFile(root, "a.wav", "real object")
            try store.put(contentsOf: source, expecting: hash)

            let shard = store.objectsFolder.appendingPathComponent(String(hash.prefix(2)))
            try Data().write(to: shard.appendingPathComponent(".DS_Store"))
            try Data().write(to: shard.appendingPathComponent("notahash.tmp"))
            try FileManager.default.createDirectory(
                at: store.objectsFolder.appendingPathComponent("not-a-shard"),
                withIntermediateDirectories: true)

            #expect(try store.allObjects() == [hash])
        }
    }

    @Test func anObjectFiledUnderTheWrongShardIsNotListed() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let hash = FileHash.sha256Hex(Data("x".utf8))
            let wrongShard = store.objectsFolder.appendingPathComponent("zz", isDirectory: true)
            try FileManager.default.createDirectory(at: wrongShard, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: wrongShard.appendingPathComponent(hash))

            #expect(try store.allObjects().isEmpty)
        }
    }

    @Test func removingAnObjectIsIdempotent() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let (source, hash) = try makeFile(root, "a.wav", "bye")
            try store.put(contentsOf: source, expecting: hash)

            try store.remove(sha256: hash)
            try store.remove(sha256: hash)
            #expect(try !store.contains(hash))
        }
    }

    /// The default copier has to survive a file larger than one chunk, since every real bounce is.
    @Test func theStreamingCopierHandlesAFileBiggerThanOneChunk() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let bytes = Data((0..<(FileHash.defaultChunkSize * 2 + 7)).map { UInt8($0 % 251) })
            let source = root.appendingPathComponent("big.wav")
            try bytes.write(to: source)
            let hash = FileHash.sha256Hex(bytes)

            let result = try store.put(contentsOf: source, expecting: hash)

            #expect(result.size == Int64(bytes.count))
            #expect(try Data(contentsOf: try store.objectFile(for: hash)) == bytes)
        }
    }

    @Test func anEmptyFileIsStillAnObject() throws {
        try withDestination { root in
            let store = ObjectStore(destination: root)
            let (source, hash) = try makeFile(root, "empty.wav", "")
            let result = try store.put(contentsOf: source, expecting: hash)
            #expect(result.wrote)
            #expect(result.size == 0)
            #expect(try store.verify(sha256: hash))
        }
    }
}
