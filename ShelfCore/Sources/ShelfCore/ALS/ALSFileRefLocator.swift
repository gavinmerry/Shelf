import Foundation

/// The three `SampleRef/FileRef` fields archive collect rewrites — and the only three it may.
/// `OriginalFileSize` and `OriginalCrc` are deliberately left describing the original file
/// (DESIGN.md §6.2 and §11).
public enum ALSFileRefField: String, Sendable, Equatable, CaseIterable {
    case relativePathType = "RelativePathType"
    case relativePath = "RelativePath"
    case path = "Path"

    /// The element name Live writes, which is also the raw value.
    public var elementName: String { rawValue }

    init?(elementName: String) {
        self.init(rawValue: elementName)
    }
}

/// Which quote character an attribute value is wrapped in, so a rewrite can keep it.
public enum ALSAttributeQuote: UInt8, Sendable, Equatable {
    case double = 0x22
    case single = 0x27
}

/// One editable value: where its bytes are, how they are quoted, and what they mean.
public struct ALSFileRefValue: Sendable, Equatable {
    /// Byte offsets into the decompressed XML, counted from its first byte. The range covers
    /// exactly the bytes *between* the quotes, so a splice touches neither quote.
    public var range: Range<Int>
    public var quote: ALSAttributeQuote
    /// The value as `XMLParser` reports it: entity references resolved and whitespace
    /// normalised. This is what makes the locator comparable with `ALSParser` field by field.
    public var value: String

    public init(range: Range<Int>, quote: ALSAttributeQuote, value: String) {
        self.range = range
        self.quote = quote
        self.value = value
    }
}

/// One sample `FileRef` in the document, identified by its position in `ALSDocument.sampleRefs`.
///
/// A field is `nil` when the element is absent, or present without a `Value` attribute — Live 12
/// writes neither, but an edit aimed at a field that is not there must fail loudly rather than
/// invent an element, so the splicer refuses it.
///
/// `valuelessFields` tells those two cases apart. A `RelativePath` element carrying nested
/// `PathElement` children instead of a `Value` attribute is the **legacy form Live 10/11 wrote**
/// (`docs/als-format-findings.md`), and it is worth distinguishing because the two want different
/// words: an absent element is a set Shelf does not understand, while the nested form is simply an
/// older set, for which DESIGN.md §6.2's "I'll do Collect All and Save in Live" is the right
/// fallback (GitHub #41).
public struct ALSFileRefSite: Sendable, Equatable {
    /// Position in `ALSDocument.sampleRefs`: document order, before de-duplication.
    public var index: Int
    public var relativePathType: ALSFileRefValue?
    public var relativePath: ALSFileRefValue?
    public var path: ALSFileRefValue?
    /// Fields whose element is present but carries no `Value` attribute.
    public var valuelessFields: Set<ALSFileRefField>

    public init(
        index: Int,
        relativePathType: ALSFileRefValue? = nil,
        relativePath: ALSFileRefValue? = nil,
        path: ALSFileRefValue? = nil,
        valuelessFields: Set<ALSFileRefField> = []
    ) {
        self.index = index
        self.relativePathType = relativePathType
        self.relativePath = relativePath
        self.path = path
        self.valuelessFields = valuelessFields
    }

    /// True when this reference uses the nested `PathElement` form rather than a flat attribute.
    ///
    /// Only `RelativePath` and `Path` ever took the nested form; a `RelativePathType` without a
    /// value is something else entirely and should not be excused as "an older Live".
    public var usesLegacyNestedPath: Bool {
        valuelessFields.contains(.relativePath) || valuelessFields.contains(.path)
    }

    public subscript(field: ALSFileRefField) -> ALSFileRefValue? {
        get {
            switch field {
            case .relativePathType: return relativePathType
            case .relativePath: return relativePath
            case .path: return path
            }
        }
        set {
            switch field {
            case .relativePathType: relativePathType = newValue
            case .relativePath: relativePath = newValue
            case .path: path = newValue
            }
        }
    }
}

public struct ALSFileRefMap: Sendable, Equatable {
    /// In the same order as `ALSDocument.sampleRefs`, so `sites[i]` and `sampleRefs[i]` are the
    /// same `FileRef`. The splicer refuses to write anything if the two counts disagree.
    public var sites: [ALSFileRefSite]
    /// Preset and other non-sample `FileRef`s, counted only so a test can show both passes
    /// classify every `FileRef` the same way.
    public var nonSampleFileRefCount: Int

    public init(sites: [ALSFileRefSite], nonSampleFileRefCount: Int) {
        self.sites = sites
        self.nonSampleFileRefCount = nonSampleFileRefCount
    }

    /// Indices of the references written in Live 10/11's nested `PathElement` form, which the
    /// splicer cannot rewrite (GitHub #41). Empty for every set Live 12 writes.
    public var legacyNestedPathSiteIndices: [Int] {
        sites.filter(\.usesLegacyNestedPath).map(\.index)
    }
}

public enum ALSFileRefScanError: Error, Sendable, Equatable {
    case unterminatedTag(offset: Int)
    case malformedTag(offset: Int, detail: String)
    /// Something beginning `<!` that is neither a comment nor CDATA — a DOCTYPE, most likely.
    case unsupportedConstruct(offset: Int, detail: String)
    case mismatchedEndTag(expected: String?, found: String, offset: Int)
    case unterminatedElement(name: String)
    case unknownEntity(String, offset: Int)
}

extension ALSFileRefScanError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .unterminatedTag(let offset):
            return "A tag starting at byte \(offset) is never closed."
        case .malformedTag(let offset, let detail):
            return "Malformed tag at byte \(offset): \(detail)."
        case .unsupportedConstruct(let offset, let detail):
            return "Unsupported XML construct at byte \(offset): \(detail)."
        case .mismatchedEndTag(let expected, let found, let offset):
            return "</\(found)> at byte \(offset) closes <\(expected ?? "nothing")>."
        case .unterminatedElement(let name):
            return "The document ends inside <\(name)>."
        case .unknownEntity(let name, let offset):
            return "Unknown entity reference &\(name); at byte \(offset)."
        }
    }
}

/// Finds the byte ranges of `Path`, `RelativePath` and `RelativePathType` inside every sample
/// `FileRef` of a decompressed `.als`.
///
/// **Why a second pass.** `ALSParser` is a SAX reader built on `XMLParser`, which reports no byte
/// offsets at all: `lineNumber`/`columnNumber` describe libxml2's position in its own buffer, are
/// counted in characters rather than bytes, and point at the end of a node, not at an attribute
/// value. Archive collect needs to replace a few hundred bytes of a two-megabyte file and leave
/// every other byte alone (CLAUDE.md, DESIGN.md §6.2), which is a question about offsets. So this
/// is a separate, deliberately strict pass over the same bytes.
///
/// **Strict means strict.** The scanner handles exactly what Live writes — elements, attributes,
/// the XML declaration, comments and CDATA — and throws on anything else rather than guessing its
/// extent. A DOCTYPE, for instance, can contain quoted strings and nested declarations; skipping
/// it by eye could silently swallow a `FileRef` and shift every index after it. An unreadable set
/// is a refused archive; a misread one is an archive full of the wrong sounds.
///
/// **Agreeing with `ALSParser` is the point.** The sample rule is not re-interpreted here: a
/// `FileRef` is a sample if and only if its immediate parent is `SampleRef` (DESIGN.md §4.8), and
/// the depth bookkeeping below is the same state machine `ALSParser.startFileRefs` runs, so
/// `sites[i]` is `sampleRefs[i]`. The splicer verifies that at runtime and the tests check it
/// against every fixture set.
///
/// Nothing here requires an `<Ableton>` root, so the scanner can be tested on a fragment; the
/// splicer parses with `ALSParser`, which does require one.
public enum ALSFileRefLocator {
    public static func locate(xml: Data) throws -> ALSFileRefMap {
        var scanner = XMLTagScanner([UInt8](xml))
        var stack: [String] = []
        var sites: [ALSFileRefSite] = []
        var nonSampleFileRefCount = 0
        // The depth of the FileRef currently open, and its site, if it is a sample one.
        var fileRefDepth: Int?
        var openSite: Int?

        while let tag = try scanner.next() {
            switch tag {
            case .start(let name, let attributes, let isSelfClosing, _):
                let depth = stack.count

                if name == "FileRef" {
                    // Any FileRef claims the depth, exactly as ALSParser does, so a non-sample one
                    // nested under a sample one would shadow it in both passes rather than in one.
                    fileRefDepth = depth
                    if stack.last == "SampleRef" {
                        openSite = sites.count
                        sites.append(ALSFileRefSite(index: sites.count))
                    } else {
                        openSite = nil
                        nonSampleFileRefCount += 1
                    }
                    // A self-closing `<FileRef />` opens and closes at once: an empty sample slot,
                    // which `ALSParser` still counts as a sample ref (DESIGN.md §4.8).
                    if isSelfClosing {
                        fileRefDepth = nil
                        openSite = nil
                    }
                } else if let fileRefDepth, let openSite, depth == fileRefDepth + 1,
                          let field = ALSFileRefField(elementName: name) {
                    if let attribute = scanner.attribute(named: Self.valueAttribute, in: attributes) {
                        // Last one wins if a field is somehow written twice, which is what
                        // ALSParser does with the same input.
                        sites[openSite][field] = ALSFileRefValue(
                            range: attribute.valueRange,
                            quote: attribute.quote,
                            value: try scanner.decodedValue(of: attribute))
                    } else {
                        // The element is here but carries no value, so there is no range to splice.
                        // Recorded rather than ignored: it is how the Live 10/11 nested
                        // `PathElement` form is told apart from a field that is simply absent
                        // (GitHub #41), and the two deserve different explanations.
                        sites[openSite].valuelessFields.insert(field)
                    }
                }

                if !isSelfClosing { stack.append(name) }

            case .end(let name, let offset):
                guard let top = stack.last, top == name else {
                    throw ALSFileRefScanError.mismatchedEndTag(
                        expected: stack.last, found: name, offset: offset)
                }
                stack.removeLast()
                if let depth = fileRefDepth, stack.count == depth {
                    fileRefDepth = nil
                    openSite = nil
                }
            }
        }

        guard let unterminated = stack.last else {
            return ALSFileRefMap(sites: sites, nonSampleFileRefCount: nonSampleFileRefCount)
        }
        throw ALSFileRefScanError.unterminatedElement(name: unterminated)
    }

    private static let valueAttribute = Array("Value".utf8)
}

// MARK: - Byte scanner

private enum Byte {
    static let tab: UInt8 = 0x09
    static let newline: UInt8 = 0x0A
    static let carriageReturn: UInt8 = 0x0D
    static let space: UInt8 = 0x20
    static let exclamation: UInt8 = 0x21
    static let doubleQuote: UInt8 = 0x22
    static let hash: UInt8 = 0x23
    static let ampersand: UInt8 = 0x26
    static let singleQuote: UInt8 = 0x27
    static let slash: UInt8 = 0x2F
    static let semicolon: UInt8 = 0x3B
    static let lessThan: UInt8 = 0x3C
    static let equals: UInt8 = 0x3D
    static let greaterThan: UInt8 = 0x3E
    static let question: UInt8 = 0x3F

    static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == space || byte == tab || byte == newline || byte == carriageReturn
    }

    /// Permissive about name characters and strict about the delimiters that end a name: an
    /// element called `Fields.0` is real, and anything containing `<`, `>`, `=`, `/` or a quote
    /// means the scanner has lost its place.
    static func isNameByte(_ byte: UInt8) -> Bool {
        switch byte {
        case slash, greaterThan, lessThan, equals, doubleQuote, singleQuote:
            return false
        default:
            return byte > space
        }
    }
}

/// A minimal, strict XML tag reader that reports byte ranges. Attribute values are parsed rather
/// than skipped to the next `>`, because `>` is legal inside one (`Value="a>b"`) and a scan to the
/// nearest `>` would end the tag in the middle of a path.
private struct XMLTagScanner {
    struct Attribute {
        var nameRange: Range<Int>
        var valueRange: Range<Int>
        var quote: ALSAttributeQuote
    }

    enum Tag {
        case start(name: String, attributes: [Attribute], isSelfClosing: Bool, offset: Int)
        case end(name: String, offset: Int)
    }

    private let bytes: [UInt8]
    private var cursor = 0

    private static let commentStart = Array("<!--".utf8)
    private static let commentEnd = Array("-->".utf8)
    private static let cdataStart = Array("<![CDATA[".utf8)
    private static let cdataEnd = Array("]]>".utf8)
    private static let processingInstructionEnd = Array("?>".utf8)

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    mutating func next() throws -> Tag? {
        while cursor < bytes.count {
            guard bytes[cursor] == Byte.lessThan else {
                // Character data. Nothing in an `.als` keeps a sample path here.
                cursor += 1
                continue
            }
            let offset = cursor
            guard cursor + 1 < bytes.count else {
                throw ALSFileRefScanError.unterminatedTag(offset: offset)
            }
            switch bytes[cursor + 1] {
            case Byte.question:
                try skip(past: Self.processingInstructionEnd, startingAt: offset + 2, tagOffset: offset)
            case Byte.exclamation:
                try skipMarkupDeclaration(at: offset)
            case Byte.slash:
                return try readEndTag(at: offset)
            default:
                return try readStartTag(at: offset)
            }
        }
        return nil
    }

    func attribute(named name: [UInt8], in attributes: [Attribute]) -> Attribute? {
        attributes.first { attribute in
            attribute.nameRange.count == name.count
                && !zip(attribute.nameRange, name).contains { bytes[$0] != $1 }
        }
    }

    /// Resolves an attribute value the way an XML parser does, so it can be compared with what
    /// `ALSParser` reports: line endings are normalised, literal tabs and newlines become spaces,
    /// and entity and character references are expanded.
    func decodedValue(of attribute: Attribute) throws -> String {
        var out: [UInt8] = []
        out.reserveCapacity(attribute.valueRange.count)
        var index = attribute.valueRange.lowerBound
        let end = attribute.valueRange.upperBound

        while index < end {
            switch bytes[index] {
            case Byte.carriageReturn:
                // CRLF collapses to one LF before normalisation turns it into one space.
                out.append(Byte.space)
                index += (index + 1 < end && bytes[index + 1] == Byte.newline) ? 2 : 1
            case Byte.newline, Byte.tab:
                out.append(Byte.space)
                index += 1
            case Byte.ampersand:
                let (scalar, next) = try decodeReference(from: index, limit: end)
                out.append(contentsOf: Array(String(scalar).utf8))
                index = next
            default:
                out.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: Tags

    private mutating func readStartTag(at offset: Int) throws -> Tag {
        cursor = offset + 1
        let nameRange = try readNameRange(tagOffset: offset)
        var attributes: [Attribute] = []

        while true {
            let separated = skipWhitespace()
            guard cursor < bytes.count else {
                throw ALSFileRefScanError.unterminatedTag(offset: offset)
            }
            if bytes[cursor] == Byte.greaterThan {
                cursor += 1
                return .start(
                    name: string(nameRange), attributes: attributes,
                    isSelfClosing: false, offset: offset)
            }
            if bytes[cursor] == Byte.slash {
                guard cursor + 1 < bytes.count, bytes[cursor + 1] == Byte.greaterThan else {
                    throw ALSFileRefScanError.malformedTag(offset: offset, detail: "expected '/>'")
                }
                cursor += 2
                return .start(
                    name: string(nameRange), attributes: attributes,
                    isSelfClosing: true, offset: offset)
            }
            guard separated else {
                throw ALSFileRefScanError.malformedTag(
                    offset: offset, detail: "attributes must be separated by whitespace")
            }
            attributes.append(try readAttribute(tagOffset: offset))
        }
    }

    private mutating func readEndTag(at offset: Int) throws -> Tag {
        cursor = offset + 2
        let nameRange = try readNameRange(tagOffset: offset)
        skipWhitespace()
        guard cursor < bytes.count, bytes[cursor] == Byte.greaterThan else {
            throw ALSFileRefScanError.malformedTag(offset: offset, detail: "expected '>'")
        }
        cursor += 1
        return .end(name: string(nameRange), offset: offset)
    }

    private mutating func readAttribute(tagOffset: Int) throws -> Attribute {
        let nameRange = try readNameRange(tagOffset: tagOffset)
        skipWhitespace()
        guard cursor < bytes.count, bytes[cursor] == Byte.equals else {
            throw ALSFileRefScanError.malformedTag(offset: tagOffset, detail: "expected '='")
        }
        cursor += 1
        skipWhitespace()
        guard cursor < bytes.count, let quote = ALSAttributeQuote(rawValue: bytes[cursor]) else {
            throw ALSFileRefScanError.malformedTag(
                offset: tagOffset, detail: "attribute values must be quoted")
        }
        cursor += 1

        let start = cursor
        while cursor < bytes.count, bytes[cursor] != quote.rawValue {
            guard bytes[cursor] != Byte.lessThan else {
                throw ALSFileRefScanError.malformedTag(
                    offset: tagOffset, detail: "'<' is not allowed in an attribute value")
            }
            cursor += 1
        }
        guard cursor < bytes.count else {
            throw ALSFileRefScanError.unterminatedTag(offset: tagOffset)
        }
        let valueRange = start..<cursor
        cursor += 1
        return Attribute(nameRange: nameRange, valueRange: valueRange, quote: quote)
    }

    private mutating func skipMarkupDeclaration(at offset: Int) throws {
        if matches(Self.commentStart, at: offset) {
            try skip(
                past: Self.commentEnd,
                startingAt: offset + Self.commentStart.count, tagOffset: offset)
            return
        }
        if matches(Self.cdataStart, at: offset) {
            try skip(
                past: Self.cdataEnd,
                startingAt: offset + Self.cdataStart.count, tagOffset: offset)
            return
        }
        throw ALSFileRefScanError.unsupportedConstruct(offset: offset, detail: preview(at: offset))
    }

    // MARK: Primitives

    private mutating func readNameRange(tagOffset: Int) throws -> Range<Int> {
        let start = cursor
        while cursor < bytes.count, Byte.isNameByte(bytes[cursor]) { cursor += 1 }
        guard cursor > start else {
            throw ALSFileRefScanError.malformedTag(
                offset: tagOffset, detail: "expected an element or attribute name")
        }
        return start..<cursor
    }

    /// Returns whether it skipped anything, which is how a start tag tells `A="1"B="2"` (illegal)
    /// from `A="1" B="2"`.
    @discardableResult
    private mutating func skipWhitespace() -> Bool {
        let start = cursor
        while cursor < bytes.count, Byte.isWhitespace(bytes[cursor]) { cursor += 1 }
        return cursor > start
    }

    private mutating func skip(past literal: [UInt8], startingAt index: Int, tagOffset: Int) throws {
        var index = index
        while index + literal.count <= bytes.count {
            if matches(literal, at: index) {
                cursor = index + literal.count
                return
            }
            index += 1
        }
        throw ALSFileRefScanError.unterminatedTag(offset: tagOffset)
    }

    private func matches(_ literal: [UInt8], at index: Int) -> Bool {
        guard index + literal.count <= bytes.count else { return false }
        for offset in 0..<literal.count where bytes[index + offset] != literal[offset] {
            return false
        }
        return true
    }

    private func string(_ range: Range<Int>) -> String {
        String(decoding: bytes[range], as: UTF8.self)
    }

    /// The first few bytes of an unsupported construct, for an error a human can act on.
    private func preview(at offset: Int) -> String {
        string(offset..<min(offset + 12, bytes.count))
    }

    /// `&amp;`-style entity references and `&#...;` character references. Anything else throws:
    /// a DTD-declared entity would need a DTD, which this scanner refuses to read.
    private func decodeReference(from index: Int, limit: Int) throws -> (Unicode.Scalar, Int) {
        var cursor = index + 1
        while cursor < limit, bytes[cursor] != Byte.semicolon { cursor += 1 }
        guard cursor < limit else {
            throw ALSFileRefScanError.unknownEntity(string((index + 1)..<limit), offset: index)
        }
        let body = (index + 1)..<cursor
        let next = cursor + 1

        if bytes[body.lowerBound] == Byte.hash {
            let digits = string((body.lowerBound + 1)..<body.upperBound)
            let code: UInt32? = digits.hasPrefix("x") || digits.hasPrefix("X")
                ? UInt32(digits.dropFirst(), radix: 16)
                : UInt32(digits, radix: 10)
            guard let code, let scalar = Unicode.Scalar(code) else {
                throw ALSFileRefScanError.unknownEntity(string(body), offset: index)
            }
            return (scalar, next)
        }

        switch string(body) {
        case "amp": return ("&", next)
        case "lt": return ("<", next)
        case "gt": return (">", next)
        case "quot": return ("\"", next)
        case "apos": return ("'", next)
        case let name: throw ALSFileRefScanError.unknownEntity(name, offset: index)
        }
    }
}
