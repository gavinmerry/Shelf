import Foundation

/// CRC-32 (IEEE 802.3, the reflected `0xEDB88320` polynomial) — the checksum gzip puts in its
/// trailer, so `ALSGzip` can write a container every gunzip, Live's included, accepts.
///
/// Hand-written for the same reason `SHA256Hasher` is: `ShelfCore` is portable (Foundation and GRDB
/// only), so there is no zlib to borrow `crc32()` from. It is a checksum, not a hash — it detects a
/// damaged stream, never a forged one, and nothing in Shelf should use it where SHA-256 belongs
/// (`FileHash`).
///
/// Streaming in the shape of `SHA256Hasher`: `update` takes any chunk sizes and the result depends
/// only on the bytes, because a stored-block DEFLATE writer hands over the payload a block at a
/// time and never has the whole set in one buffer. There is deliberately no file-reading variant —
/// a set is read whole by `ALSParser`, and an 800 MB sample is SHA-256's job, not this one's.
public struct CRC32: Sendable {
    /// The running register, pre-inversion. Starts all-ones so leading zero bytes still move it.
    private var register: UInt32 = 0xFFFF_FFFF

    public init() {}

    public mutating func update(_ bytes: Data) {
        bytes.withUnsafeBytes { update($0) }
    }

    public mutating func update(_ bytes: UnsafeRawBufferPointer) {
        guard !bytes.isEmpty else { return }
        // The register is lifted into a local and handed back as the closure's result rather than
        // mutated through a capture: this package builds in Swift 6 language mode, where mutating
        // a captured `var` is a trap waiting for the day the closure becomes `@Sendable`.
        let start = register
        register = Self.table.withUnsafeBufferPointer { table in
            var value = start
            for byte in bytes {
                value = table[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8)
            }
            return value
        }
    }

    /// Non-mutating so it can be called more than once: the final inversion is applied to a copy,
    /// never folded back into the register (the same contract as `SHA256Hasher.finalizeHex`).
    public func finalize() -> UInt32 {
        register ^ 0xFFFF_FFFF
    }

    public static func checksum(_ bytes: Data) -> UInt32 {
        var crc = CRC32()
        crc.update(bytes)
        return crc.finalize()
    }

    /// Built once rather than written out as 256 literals, so the polynomial stays readable and a
    /// typo cannot hide in a wall of hex.
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 {
            value = (value & 1) == 1 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }
}
