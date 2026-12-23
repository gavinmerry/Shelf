import Foundation

/// Fixed-Huffman DEFLATE (RFC 1951 §3.2.6), so a rewritten `.als` is not four times the size Live
/// writes (GitHub #40).
///
/// **Why fixed Huffman and not dynamic.** `ShelfCore` is portable, so there is no zlib to call, and
/// Foundation ships a raw-DEFLATE *decompressor* with no matching compressor. Fixed Huffman uses the
/// code tables RFC 1951 defines rather than tables derived from the input, so there is no tree
/// building, no code-length coding and no second pass — the part of a DEFLATE encoder most likely
/// to be subtly wrong simply is not here.
///
/// **Why LZ77 is still needed.** Fixed Huffman gives literals 0–143 an 8-bit code, which is exactly
/// what a stored block costs them. On ASCII XML — essentially all of an `.als` — entropy coding
/// alone therefore saves nothing at all. Every byte of the ratio comes from back-references, so
/// this carries a hash-chain match finder.
///
/// **Matching is greedy, not lazy.** A lazy matcher (defer a match if the next position starts a
/// longer one) buys a few more percent and costs a second decision path through the hottest, most
/// error-prone loop. Shelf writes a set once, inside archive staging, and then reads it — the ratio
/// is worth having and the last few percent of it is not worth the risk.
///
/// **The output is never larger than a stored block.** `ALSGzip` encodes both and keeps the
/// smaller, so the worst case here is the behaviour this replaced.
enum ALSDeflate {
    static let minimumMatch = 3
    static let maximumMatch = 258
    /// RFC 1951's window. A distance may not reach further back than this.
    static let windowSize = 32_768
    /// How many candidates at one hash to try before taking the best so far. Bounded because a
    /// pathological input — a megabyte of one byte — otherwise makes this quadratic.
    static let maximumChainLength = 128

    private static let hashBits = 15
    private static let hashSize = 1 << hashBits

    // MARK: - RFC 1951 §3.2.5 tables

    /// Length codes 257…285: the shortest match each encodes, and how many extra bits follow.
    /// Index 0 is code 257. Code 285 is the odd one out — it means exactly 258 with no extra bits.
    private static let lengthBases: [Int] = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
        35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258,
    ]
    private static let lengthExtraBits: [Int] = [
        0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0,
    ]

    /// Distance codes 0…29, same shape.
    private static let distanceBases: [Int] = [
        1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
        257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
    ]
    private static let distanceExtraBits: [Int] = [
        0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13,
    ]

    /// The fixed literal/length code for a symbol, and its bit length (RFC 1951 §3.2.6).
    ///
    /// Note the ranges are not in symbol order: 256–279 get the *shortest* codes, which is why
    /// end-of-block is only seven bits.
    static func fixedLiteralCode(_ symbol: Int) -> (code: UInt32, bitCount: Int) {
        switch symbol {
        case 0...143: (UInt32(0b0011_0000 + symbol), 8)
        case 144...255: (UInt32(0b1_1001_0000 + symbol - 144), 9)
        case 256...279: (UInt32(symbol - 256), 7)
        default: (UInt32(0b1100_0000 + symbol - 280), 8)
        }
    }

    /// The literal/length symbol that encodes `length`, with the extra bits to follow it.
    static func lengthCode(for length: Int) -> (symbol: Int, extraBits: Int, extra: UInt32) {
        // Walk down from the top: the first base at or below `length` is its code.
        var index = lengthBases.count - 1
        while index > 0 && lengthBases[index] > length { index -= 1 }
        return (257 + index, lengthExtraBits[index], UInt32(length - lengthBases[index]))
    }

    /// The distance code for `distance`, with its extra bits. Fixed Huffman writes the code itself
    /// as a plain 5-bit value, so only the symbol number is needed.
    static func distanceCode(for distance: Int) -> (symbol: Int, extraBits: Int, extra: UInt32) {
        var index = distanceBases.count - 1
        while index > 0 && distanceBases[index] > distance { index -= 1 }
        return (index, distanceExtraBits[index], UInt32(distance - distanceBases[index]))
    }

    // MARK: - Encoding

    /// One fixed-Huffman block carrying all of `input`, with BFINAL set, padded to a byte boundary.
    static func fixedHuffmanBlock(_ input: Data) -> Data {
        var writer = BitWriter(capacity: input.count / 2 + 64)
        writer.writeBits(1, 1) // BFINAL: this is the only block.
        writer.writeBits(1, 2) // BTYPE = 01, fixed Huffman.

        let bytes = [UInt8](input)
        if !bytes.isEmpty {
            encodeSymbols(bytes, into: &writer)
        }

        // End of block. Symbol 256, seven bits — the reason an empty stream still costs a byte.
        let end = fixedLiteralCode(256)
        writer.writeCode(end.code, end.bitCount)
        writer.alignToByte()
        return writer.bytes
    }

    private static func encodeSymbols(_ bytes: [UInt8], into writer: inout BitWriter) {
        // Hash chains over absolute positions. `head` is the most recent position for a 3-byte
        // hash; `prev` links each position to the one before it with the same hash. Int32 rather
        // than Int halves the footprint on a 2 MB set, which is the size that matters here.
        var head = [Int32](repeating: -1, count: hashSize)
        var prev = [Int32](repeating: -1, count: bytes.count)

        @inline(__always)
        func hash(at position: Int) -> Int {
            let a = Int(bytes[position])
            let b = Int(bytes[position + 1])
            let c = Int(bytes[position + 2])
            return ((a << 10) ^ (b << 5) ^ c) & (hashSize - 1)
        }

        @inline(__always)
        func insert(_ position: Int) {
            guard position + minimumMatch <= bytes.count else { return }
            let h = hash(at: position)
            prev[position] = head[h]
            head[h] = Int32(position)
        }

        var position = 0
        while position < bytes.count {
            var bestLength = 0
            var bestDistance = 0

            if position + minimumMatch <= bytes.count {
                let limit = min(maximumMatch, bytes.count - position)
                var candidate = Int(head[hash(at: position)])
                var tried = 0

                while candidate >= 0, tried < maximumChainLength {
                    let distance = position - candidate
                    // The chain runs strictly backwards, so once it leaves the window every
                    // further link does too.
                    if distance <= 0 || distance > windowSize { break }

                    var length = 0
                    while length < limit, bytes[candidate + length] == bytes[position + length] {
                        length += 1
                    }
                    if length > bestLength {
                        bestLength = length
                        bestDistance = distance
                        // Nothing can beat the longest match the input allows.
                        if length == limit { break }
                    }
                    candidate = Int(prev[candidate])
                    tried += 1
                }
            }

            if bestLength >= minimumMatch {
                let length = lengthCode(for: bestLength)
                let literal = fixedLiteralCode(length.symbol)
                writer.writeCode(literal.code, literal.bitCount)
                if length.extraBits > 0 { writer.writeBits(length.extra, length.extraBits) }

                let distance = distanceCode(for: bestDistance)
                // Fixed Huffman gives every distance code the same 5-bit representation.
                writer.writeCode(UInt32(distance.symbol), 5)
                if distance.extraBits > 0 { writer.writeBits(distance.extra, distance.extraBits) }

                // Every position the match covers still has to go in the chains, or the next
                // match cannot reference anything inside it.
                for offset in 0..<bestLength { insert(position + offset) }
                position += bestLength
            } else {
                let literal = fixedLiteralCode(Int(bytes[position]))
                writer.writeCode(literal.code, literal.bitCount)
                insert(position)
                position += 1
            }
        }
    }

    // MARK: - Bit writing

    /// DEFLATE's two bit orders in one place, which is the detail most often got wrong.
    ///
    /// Packing is **LSB-first within a byte**: the first bit of the stream is bit 0 of byte 0.
    /// Huffman codes, however, are transmitted **starting from their most significant bit**, so
    /// they have to be reversed before being packed. Everything else — BFINAL, BTYPE, and all
    /// extra bits — is packed as-is.
    struct BitWriter {
        private(set) var bytes: Data
        private var buffer: UInt32 = 0
        private var bitCount: Int = 0

        init(capacity: Int = 0) {
            bytes = Data(capacity: capacity)
        }

        mutating func writeBits(_ value: UInt32, _ count: Int) {
            guard count > 0 else { return }
            let masked = count >= 32 ? value : value & ((1 << UInt32(count)) - 1)
            buffer |= masked << UInt32(bitCount)
            bitCount += count
            while bitCount >= 8 {
                bytes.append(UInt8(truncatingIfNeeded: buffer))
                buffer >>= 8
                bitCount -= 8
            }
        }

        /// A Huffman code: the same bits, most-significant first.
        mutating func writeCode(_ code: UInt32, _ count: Int) {
            var reversed: UInt32 = 0
            for bit in 0..<count {
                reversed |= ((code >> UInt32(count - 1 - bit)) & 1) << UInt32(bit)
            }
            writeBits(reversed, count)
        }

        /// Pads with zero bits to the next byte. A DEFLATE stream always ends byte-aligned.
        mutating func alignToByte() {
            if bitCount > 0 {
                bytes.append(UInt8(truncatingIfNeeded: buffer))
                buffer = 0
                bitCount = 0
            }
        }
    }
}
