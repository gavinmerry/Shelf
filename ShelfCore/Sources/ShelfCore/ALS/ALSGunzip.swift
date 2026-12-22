import Foundation

/// Decompresses the gzip container an `.als` file is wrapped in.
///
/// Foundation's `decompressed(using: .zlib)` consumes a *raw* DEFLATE stream
/// (RFC 1951), so the gzip header and trailer are stripped here.
public enum ALSGunzip {
    public static let magic: [UInt8] = [0x1F, 0x8B]

    public static func isGzip(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        let start = data.startIndex
        return data[start] == magic[0] && data[start + 1] == magic[1]
    }

    /// Returns the decompressed bytes, or the input unchanged when it is not gzip
    /// (a hand-made or tool-written `.als` can be plain XML).
    public static func decompressIfNeeded(_ data: Data) throws -> Data {
        guard isGzip(data) else { return data }
        return try decompress(data)
    }

    public static func decompress(_ data: Data) throws -> Data {
        guard isGzip(data) else { throw ALSParseError.notGzip }
        let start = data.startIndex
        guard data.count >= 18 else { throw ALSParseError.truncatedGzip }

        let compressionMethod = data[start + 2]
        guard compressionMethod == 8 else {
            throw ALSParseError.unsupportedCompressionMethod(Int(compressionMethod))
        }

        let flags = data[start + 3]
        var cursor = start + 10
        let end = data.endIndex - 8

        func require(_ count: Int) throws {
            guard cursor + count <= end else { throw ALSParseError.truncatedGzip }
        }

        if flags & 0x04 != 0 {
            try require(2)
            let extraLength = Int(data[cursor]) | Int(data[cursor + 1]) << 8
            cursor += 2
            try require(extraLength)
            cursor += extraLength
        }
        if flags & 0x08 != 0 {
            try skipNulTerminated(data, from: &cursor, limit: end)
        }
        if flags & 0x10 != 0 {
            try skipNulTerminated(data, from: &cursor, limit: end)
        }
        if flags & 0x02 != 0 {
            try require(2)
            cursor += 2
        }

        guard cursor < end else { throw ALSParseError.truncatedGzip }
        let deflateStream = data.subdata(in: cursor..<end)
        do {
            return try (deflateStream as NSData).decompressed(using: .zlib) as Data
        } catch {
            throw ALSParseError.decompressionFailed(String(describing: error))
        }
    }

    private static func skipNulTerminated(_ data: Data, from cursor: inout Int, limit: Int) throws {
        while cursor < limit, data[cursor] != 0 { cursor += 1 }
        guard cursor < limit else { throw ALSParseError.truncatedGzip }
        cursor += 1
    }
}
