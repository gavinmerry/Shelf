import Foundation

/// Writes the gzip container an `.als` lives in — the other half of `ALSGunzip`, and the piece
/// archive collect needs before it can save a set with rewritten sample paths (DESIGN.md §6.2).
///
/// The payload is **fixed-Huffman DEFLATE** (`ALSDeflate`), with stored blocks kept as a fallback.
///
/// `ShelfCore` is portable, so there is no zlib to call, and Foundation ships a raw-DEFLATE
/// *decompressor* (`NSData.decompressed(using: .zlib)`, which `ALSGunzip` uses) with no matching
/// compressor. This originally shipped stored (BTYPE=00) blocks for that reason: perfectly legal
/// DEFLATE, read by every gunzip including Live's, and a page of code rather than a thousand lines
/// of entropy coding — which mattered because writing a set is the one thing Shelf does to a
/// project at all (principle 1).
///
/// The cost was size: the fixture's set is 457 KB as Live writes it and was 1.9 MB rewritten, about
/// 4× (GitHub #40). `ALSDeflate` now encodes a fixed-Huffman block instead — fixed tables, so no
/// tree building, and the compression comes from LZ77 back-references.
///
/// **Both are encoded and the smaller is kept.** Fixed Huffman gives literals 0–143 an 8-bit code,
/// exactly what a stored block costs them, so an input with no repetition compresses to slightly
/// *more* than it started as. Choosing per stream means this is never worse than the stored writer
/// it replaced, and `ALSGzipTests` asserts that on random bytes.
///
/// Output is deterministic — compressing the same XML twice gives the same bytes — because MTIME
/// defaults to RFC 1952's "no time available" rather than to `Date()`.
public enum ALSGzip {
    /// RFC 1951 gives a stored block a 16-bit LEN, so anything longer is split across blocks.
    public static let maximumStoredBlockLength = 65_535

    /// Deflate. The only method `ALSGunzip` accepts, and the only one RFC 1952 defines.
    private static let deflateMethod: UInt8 = 0x08
    /// OS 255, "unknown". Live writes 0x13 in the fixture; every reader ignores the field, and
    /// claiming a filesystem from a portable target would be a guess.
    private static let unknownOperatingSystem: UInt8 = 0xFF

    /// Wraps `xml` in a gzip container `ALSGunzip.decompress` reads back byte-for-byte.
    ///
    /// Nothing here can fail — neither encoder has an error case — so this does not throw, unlike
    /// its mirror image.
    public static func compress(_ xml: Data, modificationTime: Date? = nil) -> Data {
        let payload = smallestPayload(for: xml)
        var out = Data(capacity: 10 + payload.count + 8)

        out.append(contentsOf: ALSGunzip.magic)
        out.append(deflateMethod)
        out.append(0x00) // FLG: no extra field, no name, no comment, no header CRC.
        appendLittleEndian(modificationTimeField(modificationTime), to: &out)
        out.append(0x00) // XFL: no compressor hint to give.
        out.append(unknownOperatingSystem)

        out.append(payload)

        appendLittleEndian(CRC32.checksum(xml), to: &out)
        // ISIZE is the uncompressed size modulo 2^32, so a >4 GiB input truncates by design.
        appendLittleEndian(UInt32(truncatingIfNeeded: xml.count), to: &out)
        return out
    }

    /// Fixed-Huffman unless stored would be smaller, which happens only on input with nothing to
    /// back-reference. Both are correct DEFLATE; this is purely a size choice, and encoding twice
    /// costs far less than the write it is part of.
    private static func smallestPayload(for xml: Data) -> Data {
        let compressed = ALSDeflate.fixedHuffmanBlock(xml)

        var stored = Data(capacity: 5 * (xml.count / maximumStoredBlockLength + 1) + xml.count)
        appendStoredBlocks(xml, to: &stored)

        return compressed.count <= stored.count ? compressed : stored
    }

    /// Emits the payload as stored blocks, BFINAL set on the last one only. An empty input still
    /// gets one block: a DEFLATE stream with no final block is truncated, not empty.
    private static func appendStoredBlocks(_ payload: Data, to out: inout Data) {
        var offset = 0
        repeat {
            let length = min(maximumStoredBlockLength, payload.count - offset)
            let isFinal = offset + length >= payload.count
            // BFINAL in bit 0, BTYPE=00 in bits 1-2. The remaining five bits are the padding that
            // takes a stored block to a byte boundary, so every block starts byte-aligned and no
            // bit-level writer is needed.
            out.append(isFinal ? 0x01 : 0x00)
            let len = UInt16(length)
            appendLittleEndian(len, to: &out)
            appendLittleEndian(~len, to: &out) // NLEN: LEN's one's complement, as RFC 1951 requires.
            let start = payload.index(payload.startIndex, offsetBy: offset)
            out.append(payload[start..<payload.index(start, offsetBy: length)])
            offset += length
        } while offset < payload.count
    }

    /// RFC 1952 MTIME: Unix seconds, or 0 for "no time available". A date before 1970 or past the
    /// 2106 rollover has no representation, so it is reported as unknown rather than wrapped.
    private static func modificationTimeField(_ date: Date?) -> UInt32 {
        guard let date else { return 0 }
        let seconds = date.timeIntervalSince1970.rounded(.down)
        guard seconds >= 0, seconds <= Double(UInt32.max) else { return 0 }
        return UInt32(seconds)
    }

    private static func appendLittleEndian(_ value: UInt32, to out: inout Data) {
        out.append(UInt8(truncatingIfNeeded: value))
        out.append(UInt8(truncatingIfNeeded: value >> 8))
        out.append(UInt8(truncatingIfNeeded: value >> 16))
        out.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    private static func appendLittleEndian(_ value: UInt16, to out: inout Data) {
        out.append(UInt8(truncatingIfNeeded: value))
        out.append(UInt8(truncatingIfNeeded: value >> 8))
    }
}
