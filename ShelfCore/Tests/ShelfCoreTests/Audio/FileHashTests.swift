import Foundation
import Testing
@testable import ShelfCore

@Suite("File hashing")
struct FileHashTests {
    /// FIPS 180-4 / NIST test vectors.
    static let vectors: [(message: String, digest: String)] = [
        ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
        (
            "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        ),
        (
            "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno"
                + "ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
            "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"
        ),
    ]

    @discardableResult
    static func withTempDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-hash-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    static func bytes(_ count: Int, seed: UInt64 = 1) -> Data {
        var state = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        var out = Data(capacity: count)
        for _ in 0..<count {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            out.append(UInt8(truncatingIfNeeded: state >> 24))
        }
        return out
    }

    @Test func matchesThePublishedVectors() {
        for vector in Self.vectors {
            #expect(FileHash.sha256Hex(Data(vector.message.utf8)) == vector.digest, "\(vector.message)")
        }
    }

    @Test func matchesTheMillionCharacterVector() {
        let message = Data(repeating: UInt8(ascii: "a"), count: 1_000_000)
        #expect(
            FileHash.sha256Hex(message)
                == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    @Test func aStreamedDigestDoesNotDependOnWhereTheChunksFall() {
        let message = Data(Self.vectors[3].message.utf8)
        for split in [1, 2, 3, 55, 63, 64, 65, 112, 113, 119, 120] {
            var hasher = SHA256Hasher()
            var offset = 0
            while offset < message.count {
                let end = min(offset + split, message.count)
                hasher.update(message[offset..<end])
                offset = end
            }
            #expect(hasher.finalizeHex() == Self.vectors[3].digest, "split \(split)")
        }
    }

    @Test func emptyUpdatesDoNotChangeTheDigest() {
        var hasher = SHA256Hasher()
        hasher.update(Data())
        hasher.update(Data("abc".utf8))
        hasher.update(Data())
        #expect(hasher.finalizeHex() == Self.vectors[1].digest)
        // Finalising twice gives the same answer: the padding is not folded into the state.
        #expect(hasher.finalizeHex() == Self.vectors[1].digest)
    }

    @Test func hashingAFileMatchesHashingItsBytesAtEveryChunkSize() throws {
        let payload = Self.bytes(5_000, seed: 7)
        let expected = FileHash.sha256Hex(payload)
        try Self.withTempDirectory { directory in
            let url = directory.appendingPathComponent("bounce.wav")
            try payload.write(to: url)
            for chunk in [1, 7, 63, 64, 65, 127, 128, 999, 4096, 1 << 20] {
                #expect(
                    try FileHash.sha256Hex(contentsOf: url, chunkSize: chunk) == expected,
                    "chunk \(chunk)")
            }
        }
    }

    @Test func anEmptyFileHashesToTheEmptyVector() throws {
        try Self.withTempDirectory { directory in
            let url = directory.appendingPathComponent("empty.wav")
            try Data().write(to: url)
            #expect(try FileHash.sha256Hex(contentsOf: url) == Self.vectors[0].digest)
        }
    }

    @Test func oneChangedByteChangesTheHash() throws {
        var payload = Self.bytes(4_096, seed: 11)
        try Self.withTempDirectory { directory in
            let first = directory.appendingPathComponent("a.wav")
            let copy = directory.appendingPathComponent("b.wav")
            let changed = directory.appendingPathComponent("c.wav")
            try payload.write(to: first)
            try payload.write(to: copy)
            payload[2_000] = payload[2_000] &+ 1
            try payload.write(to: changed)

            let hash = try FileHash.sha256Hex(contentsOf: first)
            #expect(try FileHash.sha256Hex(contentsOf: copy) == hash)
            #expect(try FileHash.sha256Hex(contentsOf: changed) != hash)
            #expect(hash.count == 64)
        }
    }

    @Test func hashingAMissingFileThrows() {
        Self.withTempDirectory { directory in
            #expect(throws: (any Error).self) {
                try FileHash.sha256Hex(contentsOf: directory.appendingPathComponent("gone.wav"))
            }
        }
    }
}
