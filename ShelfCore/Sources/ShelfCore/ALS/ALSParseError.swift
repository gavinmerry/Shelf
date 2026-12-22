import Foundation

public enum ALSParseError: Error, Sendable, Equatable {
    case notGzip
    case truncatedGzip
    case unsupportedCompressionMethod(Int)
    case decompressionFailed(String)
    case malformedXML(line: Int, column: Int, message: String)
    case missingAbletonRoot
}

extension ALSParseError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .notGzip:
            return "Not a gzip-compressed file."
        case .truncatedGzip:
            return "The gzip container is truncated."
        case .unsupportedCompressionMethod(let method):
            return "Unsupported gzip compression method \(method)."
        case .decompressionFailed(let detail):
            return "Could not decompress the set: \(detail)"
        case .malformedXML(let line, let column, let message):
            return "Malformed XML at line \(line), column \(column): \(message)"
        case .missingAbletonRoot:
            return "The file has no <Ableton> root element."
        }
    }
}
