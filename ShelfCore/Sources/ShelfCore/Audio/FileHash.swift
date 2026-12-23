import Foundation

/// SHA-256 (FIPS 180-4) of a file's bytes: the cache key for a bounce's analysis (DESIGN.md §4.9)
/// and the dedup key for SoundCloud uploads (DESIGN.md §8).
///
/// Hand-written rather than CryptoKit so `ShelfCore` stays portable, and streamed in chunks so an
/// 800 MB wav is never held in memory.
public enum FileHash {
    public static let defaultChunkSize = 1 << 20

    public static func sha256Hex(_ bytes: Data) -> String {
        var hasher = SHA256Hasher()
        hasher.update(bytes)
        return hasher.finalizeHex()
    }

    public static func sha256Hex(
        contentsOf url: URL,
        chunkSize: Int = FileHash.defaultChunkSize
    ) throws -> String {
        precondition(chunkSize > 0)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256Hasher()
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(chunk)
        }
        return hasher.finalizeHex()
    }
}

/// Streaming SHA-256. `update` may be called with any chunk sizes; the digest depends only on the
/// bytes, not on how they were split.
public struct SHA256Hasher: Sendable {
    private var state: [UInt32] = [
        0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
        0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    private var schedule = [UInt32](repeating: 0, count: 64)
    private var pending = [UInt8]()
    private var byteCount: UInt64 = 0

    public init() {
        pending.reserveCapacity(64)
    }

    public mutating func update(_ bytes: Data) {
        bytes.withUnsafeBytes { update($0) }
    }

    public mutating func update(_ bytes: UnsafeRawBufferPointer) {
        guard !bytes.isEmpty else { return }
        byteCount &+= UInt64(bytes.count)
        var start = 0

        // The state and the schedule are lifted out of `self` for the whole call: compressing
        // straight into stored properties would copy both arrays once per 64-byte block.
        var state = self.state
        var schedule = self.schedule
        defer {
            self.state = state
            self.schedule = schedule
        }

        if !pending.isEmpty {
            let wanted = min(64 - pending.count, bytes.count)
            pending.append(contentsOf: bytes[0..<wanted])
            start = wanted
            guard pending.count == 64 else { return }
            pending.withUnsafeBytes { Self.compress($0, 0, &state, &schedule) }
            pending.removeAll(keepingCapacity: true)
        }

        while bytes.count - start >= 64 {
            Self.compress(bytes, start, &state, &schedule)
            start += 64
        }
        if start < bytes.count {
            pending.append(contentsOf: bytes[start...])
        }
    }

    /// The raw 32-byte digest.
    ///
    /// PKCE needs the bytes rather than the hex: the code challenge is base64url of the digest,
    /// and base64-encoding the hex string would produce a 64-byte input and the wrong challenge.
    public func finalize() -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(32)
        for word in finalizeWords() {
            bytes.append(UInt8(truncatingIfNeeded: word >> 24))
            bytes.append(UInt8(truncatingIfNeeded: word >> 16))
            bytes.append(UInt8(truncatingIfNeeded: word >> 8))
            bytes.append(UInt8(truncatingIfNeeded: word))
        }
        return bytes
    }

    /// Non-mutating so it can be called more than once: the padding is applied to copies.
    public func finalizeHex() -> String {
        finalizeWords().map { String(format: "%08x", $0) }.joined()
    }

    private func finalizeWords() -> [UInt32] {
        var tail = pending
        let bitCount = byteCount &* 8
        tail.append(0x80)
        while tail.count % 64 != 56 { tail.append(0) }
        for shift in stride(from: 56, through: 0, by: -8) {
            tail.append(UInt8(truncatingIfNeeded: bitCount >> UInt64(shift)))
        }
        var state = self.state
        var schedule = self.schedule
        tail.withUnsafeBytes { bytes in
            for start in stride(from: 0, to: bytes.count, by: 64) {
                Self.compress(bytes, start, &state, &schedule)
            }
        }
        return state
    }

    private static let roundConstants: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    private static func compress(
        _ bytes: UnsafeRawBufferPointer,
        _ start: Int,
        _ state: inout [UInt32],
        _ schedule: inout [UInt32]
    ) {
        for index in 0..<16 {
            let offset = start + index * 4
            schedule[index] = UInt32(bytes[offset]) << 24
                | UInt32(bytes[offset + 1]) << 16
                | UInt32(bytes[offset + 2]) << 8
                | UInt32(bytes[offset + 3])
        }
        for index in 16..<64 {
            let left = schedule[index - 15]
            let right = schedule[index - 2]
            let s0 = rotateRight(left, 7) ^ rotateRight(left, 18) ^ (left >> 3)
            let s1 = rotateRight(right, 17) ^ rotateRight(right, 19) ^ (right >> 10)
            schedule[index] = schedule[index - 16] &+ s0 &+ schedule[index - 7] &+ s1
        }

        var a = state[0], b = state[1], c = state[2], d = state[3]
        var e = state[4], f = state[5], g = state[6], h = state[7]
        for index in 0..<64 {
            let s1 = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25)
            let choose = (e & f) ^ (~e & g)
            let temp1 = h &+ s1 &+ choose &+ roundConstants[index] &+ schedule[index]
            let s0 = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22)
            let majority = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 &+ majority
            h = g
            g = f
            f = e
            e = d &+ temp1
            d = c
            c = b
            b = a
            a = temp1 &+ temp2
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
        state[5] &+= f
        state[6] &+= g
        state[7] &+= h
    }

    private static func rotateRight(_ value: UInt32, _ amount: UInt32) -> UInt32 {
        (value >> amount) | (value << (32 - amount))
    }
}
