import Foundation
import Testing

import ShelfCore

@Suite("CRC-32")
struct CRC32Tests {
    /// The published CRC-32/ISO-HDLC vectors — the same values `zlib.crc32` and `gzip` produce.
    static let vectors: [(message: String, checksum: UInt32)] = [
        ("", 0x0000_0000),
        ("a", 0xE8B7_BE43),
        ("abc", 0x3524_41C2),
        ("message digest", 0x2015_9D7F),
        ("abcdefghijklmnopqrstuvwxyz", 0x4C27_50BD),
        ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", 0x1FC2_E6D2),
        ("123456789", 0xCBF4_3926),
        ("The quick brown fox jumps over the lazy dog", 0x414F_A339),
    ]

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
            #expect(
                CRC32.checksum(Data(vector.message.utf8)) == vector.checksum,
                "\(vector.message.prefix(24))")
        }
    }

    @Test func coversEveryByteValue() {
        // 0x00…0xFF exercises all 256 table entries; one wrong entry cannot hide.
        #expect(CRC32.checksum(Data((0...255).map { UInt8($0) })) == 0x2905_8C73)
    }

    @Test func leadingZeroBytesStillMoveTheRegister() {
        // The empty input is 0, but a run of zero bytes is not: skip the all-ones initial value and
        // every one of these collapses to 0, which gzip would accept and Live would not.
        #expect(CRC32.checksum(Data(repeating: 0, count: 1)) == 0xD202_EF8D)
        #expect(CRC32.checksum(Data(repeating: 0, count: 2)) == 0x41D9_12FF)
        #expect(CRC32.checksum(Data(repeating: 0, count: 4)) == 0x2144_DF1C)
        #expect(CRC32.checksum(Data(repeating: 0, count: 8)) == 0x6522_DF69)
    }

    @Test func aStreamedChecksumDoesNotDependOnWhereTheChunksFall() {
        let payload = Self.bytes(200_000, seed: 3)
        let expected = CRC32.checksum(payload)
        // 1 and 7 are the awkward sizes; 1024 is a realistic one; 65535 and 65536 straddle the
        // stored-block boundary `ALSGzip` feeds this in.
        for split in [1, 7, 1024, 4096, 65_535, 65_536, 200_000, 400_000] {
            var crc = CRC32()
            var offset = 0
            while offset < payload.count {
                let end = min(offset + split, payload.count)
                crc.update(payload[offset..<end])
                offset = end
            }
            #expect(crc.finalize() == expected, "split \(split)")
        }
    }

    @Test func emptyUpdatesDoNotChangeTheChecksum() {
        var crc = CRC32()
        crc.update(Data())
        crc.update(Data("abc".utf8))
        crc.update(Data())
        #expect(crc.finalize() == 0x3524_41C2)
        // Finalising twice gives the same answer: the inversion is not folded into the register.
        #expect(crc.finalize() == 0x3524_41C2)
    }

    @Test func oneChangedByteChangesTheChecksum() {
        var payload = Self.bytes(4_096, seed: 11)
        let original = CRC32.checksum(payload)
        payload[2_000] = payload[2_000] &+ 1
        #expect(CRC32.checksum(payload) != original)
    }

    @Test func ordersMatterAndLengthMatters() {
        // A sum-like bug passes the vectors above; these two catch it.
        #expect(CRC32.checksum(Data("abc".utf8)) != CRC32.checksum(Data("cba".utf8)))
        #expect(CRC32.checksum(Data("abc".utf8)) != CRC32.checksum(Data("abc\u{0}".utf8)))
    }
}
