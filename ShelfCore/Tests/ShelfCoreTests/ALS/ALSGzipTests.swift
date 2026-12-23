import Foundation
import Testing

import ShelfCore

@Suite("ALS gzip writer")
struct ALSGzipTests {
    /// One DEFLATE stored block, read back off the wire.
    struct StoredBlock: Equatable {
        var isFinal: Bool
        var length: Int
        var nlen: UInt16
    }

    /// Walks the stored blocks between the 10-byte header and the 8-byte trailer. Returns `nil`
    /// when the walk runs off the end, which is itself the thing a block-splitting bug breaks.
    static func storedBlocks(in container: Data) -> [StoredBlock]? {
        var blocks: [StoredBlock] = []
        var cursor = 10
        let end = container.count - 8
        while cursor < end {
            guard cursor + 5 <= end else { return nil }
            let isFinal = container[cursor] & 0x01 == 0x01
            guard container[cursor] & 0x06 == 0 else { return nil } // BTYPE must be 00, "stored".
            let length = Int(container[cursor + 1]) | Int(container[cursor + 2]) << 8
            let nlen = UInt16(container[cursor + 3]) | UInt16(container[cursor + 4]) << 8
            blocks.append(StoredBlock(isFinal: isFinal, length: length, nlen: nlen))
            cursor += 5 + length
            guard cursor <= end else { return nil }
            if isFinal { break }
        }
        return cursor == end ? blocks : nil
    }

    static func littleEndian32(_ container: Data, at offset: Int) -> UInt32 {
        UInt32(container[offset])
            | UInt32(container[offset + 1]) << 8
            | UInt32(container[offset + 2]) << 16
            | UInt32(container[offset + 3]) << 24
    }

    static func bytes(_ count: Int, seed: UInt64 = 5) -> Data {
        CRC32Tests.bytes(count, seed: seed)
    }

    @Test("Every fixture set survives gunzip → gzip → gunzip byte for byte")
    func roundTripsEveryFixtureSet() throws {
        for url in ALSFixtures.allSetsOldestFirst {
            let name = url.lastPathComponent
            let xml = try ALSGunzip.decompress(Data(contentsOf: url))
            let rewritten = ALSGzip.compress(xml)
            #expect(ALSGunzip.isGzip(rewritten), "\(name)")
            // The *compressed* bytes are not expected to match the original — gzip is not
            // canonical, and these are stored blocks where Live wrote Huffman ones. The XML is.
            #expect(try ALSGunzip.decompress(rewritten) == xml, "\(name)")
            // And again, so a second pass over Shelf's own output is proven too: archive collect
            // may rewrite a set Shelf wrote.
            let twice = ALSGzip.compress(try ALSGunzip.decompress(rewritten))
            #expect(try ALSGunzip.decompress(twice) == xml, "\(name)")
        }
    }

    @Test("Every rewritten fixture set parses to the same document as the original")
    func rewrittenSetsParseToTheSameValues() throws {
        for url in ALSFixtures.allSetsOldestFirst {
            let original = try ALSParser.parse(fileURL: url)
            let rewritten = ALSGzip.compress(try ALSGunzip.decompress(Data(contentsOf: url)))
            #expect(try ALSParser.parse(fileContents: rewritten) == original, "\(url.lastPathComponent)")
        }
    }

    @Test("A rewritten set on disk reopens with the values in fixtures/README.md")
    func aRewrittenSetOnDiskStillParses() throws {
        let directory = try makeTemporaryDirectory("gzip")
        defer { try? FileManager.default.removeItem(at: directory) }

        // Written to a temp folder, never back into `fixtures/` (principle 1).
        let target = directory.appendingPathComponent(ALSFixtures.currentSet.lastPathComponent)
        let xml = try ALSGunzip.decompress(Data(contentsOf: ALSFixtures.currentSet))
        try ALSGzip.compress(xml).write(to: target)

        let document = try ALSParser.parse(fileURL: target)
        #expect(document.version.creator == "Ableton Live 12.4.17")
        #expect(document.tempo == 139.5)
        #expect(document.trackCount == 9)
        #expect(document.sampleRefs.count == 12)
        #expect(document.nonSampleFileRefCount == 10)
        let expected = try ALSFixtures.parseCurrentSet()
        #expect(document == expected)
    }

    @Test("Writes a header and trailer gzip's own format requires")
    func writesAWellFormedHeaderAndTrailer() throws {
        let payload = Self.bytes(1_000)
        let container = ALSGzip.compress(payload)

        #expect(Array(container.prefix(4)) == [0x1F, 0x8B, 0x08, 0x00]) // magic, deflate, no flags
        #expect(Self.littleEndian32(container, at: 4) == 0) // MTIME: "no time available"
        #expect(container[8] == 0x00) // XFL
        #expect(container[9] == 0xFF) // OS: unknown

        let trailerStart = container.count - 8
        #expect(Self.littleEndian32(container, at: trailerStart) == CRC32.checksum(payload))
        #expect(Self.littleEndian32(container, at: trailerStart + 4) == UInt32(payload.count))

        // 10-byte header + one 5-byte block header + the payload + an 8-byte trailer.
        #expect(container.count == 10 + 5 + payload.count + 8)
    }

    @Test("A long payload becomes several stored blocks, only the last one final")
    func splitsALongPayloadIntoStoredBlocks() throws {
        let maximum = ALSGzip.maximumStoredBlockLength
        let payload = Self.bytes(maximum * 3 + 17)
        let container = ALSGzip.compress(payload)
        let blocks = try #require(Self.storedBlocks(in: container))

        #expect(blocks.count == 4)
        #expect(blocks.map(\.length) == [maximum, maximum, maximum, 17])
        // BFINAL on the last block only: set it early and every reader stops short; never set it
        // and the stream is truncated.
        #expect(blocks.map(\.isFinal) == [false, false, false, true])
        for block in blocks {
            #expect(block.nlen == ~UInt16(block.length), "NLEN for \(block.length)")
        }
        #expect(try ALSGunzip.decompress(container) == payload)
    }

    @Test("Round trips the sizes either side of a stored block's maximum")
    func roundTripsAroundTheBlockBoundary() throws {
        let maximum = ALSGzip.maximumStoredBlockLength
        let source = Self.bytes(maximum * 2 + 2, seed: 9)
        for count in [0, 1, maximum - 1, maximum, maximum + 1, maximum * 2, maximum * 2 + 2] {
            let payload = source.prefix(count)
            let container = ALSGzip.compress(Data(payload))

            // The round trip is the assertion that holds at every size, whichever encoding won.
            #expect(try ALSGunzip.decompress(container) == Data(payload), "size \(count)")

            // These bytes are random, so fixed Huffman cannot beat stored on any payload large
            // enough for the five-byte block header to be worth paying — but on a few bytes the
            // header dominates and the fixed block is genuinely smaller. Only check the stored
            // structure where stored is what `compress` actually chose.
            let isStored = container[10] & 0x06 == 0
            if isStored {
                let blocks = try #require(Self.storedBlocks(in: container), "size \(count)")
                #expect(blocks.count == max(1, (count + maximum - 1) / maximum), "size \(count)")
            } else {
                #expect(count < 16, "Random bytes should only beat stored when tiny, not at \(count)")
            }
        }
    }

    @Test("The empty input is still a complete stream")
    func theEmptyInputIsAValidStream() throws {
        let container = ALSGzip.compress(Data())
        // A DEFLATE stream with no final block is truncated, not empty, so a final block has to be
        // written even for nothing. An empty fixed-Huffman block is BFINAL and BTYPE (3 bits) plus
        // end-of-block (7 bits) — ten bits, so two bytes: 10 + 2 + 8. An empty *stored* block would
        // take five bytes, so the fixed block wins here and is what `compress` chooses.
        #expect(container.count == 20)
        #expect(container[10] & 0x06 == 0x02, "BTYPE should be 01, fixed Huffman")
        #expect(container[10] & 0x01 == 0x01, "BFINAL should be set on the only block")
        #expect(Self.littleEndian32(container, at: 12) == 0) // CRC-32 of nothing
        #expect(Self.littleEndian32(container, at: 16) == 0) // ISIZE
        #expect(try ALSGunzip.decompress(container).isEmpty)
    }

    @Test("Compressing the same XML twice gives the same bytes")
    func outputIsDeterministic() {
        let payload = Self.bytes(70_000, seed: 13)
        #expect(ALSGzip.compress(payload) == ALSGzip.compress(payload))
    }

    @Test("A modification time is written as little-endian Unix seconds")
    func writesTheModificationTime() {
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let container = ALSGzip.compress(Data("<Ableton/>".utf8), modificationTime: when)
        #expect(Array(container[4..<8]) == [0x00, 0xF1, 0x53, 0x65])
        #expect(Self.littleEndian32(container, at: 4) == 1_700_000_000)
    }

    @Test("A time outside the epoch is written as unknown rather than wrapped")
    func clampsAnUnrepresentableModificationTime() {
        let payload = Data("<Ableton/>".utf8)
        let before = ALSGzip.compress(payload, modificationTime: Date(timeIntervalSince1970: -1))
        // 2^33 seconds is past gzip's 2106 rollover, so there is no 32-bit field for it.
        let after = ALSGzip.compress(payload, modificationTime: Date(timeIntervalSince1970: 8_589_934_592))
        #expect(Self.littleEndian32(before, at: 4) == 0)
        #expect(Self.littleEndian32(after, at: 4) == 0)
    }
}
