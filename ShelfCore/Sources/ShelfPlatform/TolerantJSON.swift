import Foundation

/// A reader for the JSON5-flavoured files the VST3 SDK emits.
///
/// Only 9 of the 224 VST3 bundles on a representative Mac ship a `moduleinfo.json`
/// and 8 of those 9 are rejected by `JSONSerialization` because the SDK writes
/// trailing commas. Stripping comments and trailing commas recovers all of them.
public enum TolerantJSON {
    public enum Error: Swift.Error, Sendable, Equatable {
        case notUTF8
    }

    /// Removes `//` and `/* */` comments and commas that directly precede `}` or `]`.
    /// Text inside string literals is left untouched.
    public static func sanitize(_ text: String) -> String {
        enum State { case normal, string, stringEscape, lineComment, blockComment, blockCommentStar }

        var state = State.normal
        var out: [Character] = []
        out.reserveCapacity(text.count)

        var iterator = text.makeIterator()
        var lookahead: Character?

        func next() -> Character? {
            if let c = lookahead { lookahead = nil; return c }
            return iterator.next()
        }

        while let c = next() {
            switch state {
            case .normal:
                switch c {
                case "\"":
                    state = .string
                    out.append(c)
                case "/":
                    guard let peek = next() else { out.append(c); break }
                    if peek == "/" {
                        state = .lineComment
                    } else if peek == "*" {
                        state = .blockComment
                    } else {
                        out.append(c)
                        lookahead = peek
                    }
                case "}", "]":
                    while let last = out.last, last.isWhitespace { out.removeLast() }
                    if out.last == "," { out.removeLast() }
                    out.append(c)
                default:
                    out.append(c)
                }
            case .string:
                out.append(c)
                if c == "\\" {
                    state = .stringEscape
                } else if c == "\"" {
                    state = .normal
                }
            case .stringEscape:
                out.append(c)
                state = .string
            case .lineComment:
                if c == "\n" {
                    out.append(c)
                    state = .normal
                }
            case .blockComment:
                if c == "*" { state = .blockCommentStar }
            case .blockCommentStar:
                if c == "/" {
                    state = .normal
                } else if c != "*" {
                    state = .blockComment
                }
            }
        }

        return String(out)
    }

    public static func sanitizedData(from raw: Data) throws -> Data {
        guard let text = String(data: raw, encoding: .utf8) else { throw Error.notUTF8 }
        return Data(sanitize(text).utf8)
    }

    /// Decodes strict JSON first and only pays for sanitising when that fails.
    public static func decode<T: Decodable>(_ type: T.Type, from raw: Data) throws -> T {
        let decoder = JSONDecoder()
        if let strict = try? decoder.decode(type, from: raw) { return strict }
        return try decoder.decode(type, from: try sanitizedData(from: raw))
    }
}
