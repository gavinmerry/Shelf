import Foundation
import Testing

import ShelfCore

@Suite("ALS gzip container")
struct ALSGunzipTests {
    @Test("Recognises the gzip magic on a real set")
    func recognisesGzip() throws {
        let data = try Data(contentsOf: ALSFixtures.currentSet)
        #expect(ALSGunzip.isGzip(data))
    }

    @Test("Decompresses a real set to UTF-8 XML")
    func decompressesRealSet() throws {
        let data = try Data(contentsOf: ALSFixtures.currentSet)
        let xml = try ALSGunzip.decompress(data)
        #expect(xml.count > 1_000_000)
        let head = String(decoding: xml.prefix(80), as: UTF8.self)
        #expect(head.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
        #expect(head.contains("<Ableton"))
        let tail = String(decoding: xml.suffix(40), as: UTF8.self)
        #expect(tail.contains("</Ableton>"))
    }

    @Test("Decompresses every fixture set")
    func decompressesEverySet() throws {
        for url in ALSFixtures.allSetsOldestFirst {
            let xml = try ALSGunzip.decompress(Data(contentsOf: url))
            #expect(xml.count > 100_000, "\(url.lastPathComponent)")
        }
    }

    @Test("Passes plain XML through untouched")
    func passesPlainXMLThrough() throws {
        let plain = Data("<Ableton><LiveSet/></Ableton>".utf8)
        #expect(ALSGunzip.isGzip(plain) == false)
        #expect(try ALSGunzip.decompressIfNeeded(plain) == plain)
    }

    @Test("Rejects non-gzip input")
    func rejectsNonGzip() {
        #expect(throws: ALSParseError.notGzip) {
            try ALSGunzip.decompress(Data("not a set".utf8))
        }
    }

    @Test("Rejects a truncated gzip container")
    func rejectsTruncated() {
        var bytes = Data([0x1F, 0x8B, 0x08, 0x00])
        bytes.append(contentsOf: [UInt8](repeating: 0, count: 4))
        #expect(throws: ALSParseError.truncatedGzip) {
            try ALSGunzip.decompress(bytes)
        }
    }

    @Test("Rejects an unsupported compression method")
    func rejectsUnsupportedMethod() throws {
        var bytes = Data([0x1F, 0x8B, 0x0A, 0x00])
        bytes.append(contentsOf: [UInt8](repeating: 0, count: 20))
        #expect(throws: ALSParseError.unsupportedCompressionMethod(10)) {
            try ALSGunzip.decompress(bytes)
        }
    }
}
