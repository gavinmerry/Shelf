import Foundation

/// What archive collect wants done to one sample `FileRef` (DESIGN.md §6.2: point it at the
/// collected copy by setting `RelativePathType` to 3, `RelativePath` and `Path`).
///
/// A `nil` field is left exactly as Live wrote it, so a caller can change one value without
/// touching the other two. `OriginalFileSize` and `OriginalCrc` cannot be expressed at all.
public struct ALSFileRefEdit: Sendable, Equatable {
    /// Position in `ALSDocument.sampleRefs`: document order, before de-duplication. The resolver
    /// collapses references to the same file, so a caller working from `ALSSampleResolution` has
    /// to map back to every index that produced a unique sample.
    public var index: Int
    public var relativePathType: Int?
    public var relativePath: String?
    public var path: String?

    public init(
        index: Int,
        relativePathType: Int? = nil,
        relativePath: String? = nil,
        path: String? = nil
    ) {
        self.index = index
        self.relativePathType = relativePathType
        self.relativePath = relativePath
        self.path = path
    }

    /// The fields to write, as the text that goes between the quotes before escaping.
    var writes: [(field: ALSFileRefField, text: String)] {
        var writes: [(field: ALSFileRefField, text: String)] = []
        if let relativePathType { writes.append((.relativePathType, String(relativePathType))) }
        if let relativePath { writes.append((.relativePath, relativePath)) }
        if let path { writes.append((.path, path)) }
        return writes
    }
}

public enum ALSFileRefSpliceError: Error, Sendable, Equatable {
    case unknownSite(index: Int, siteCount: Int)
    case duplicateEdit(index: Int)
    /// The field's element is absent from that `FileRef`, so there is nothing to overwrite.
    /// Writing one in would mean re-serialising the element, which this code exists not to do.
    case fieldNotPresent(index: Int, field: ALSFileRefField)
    /// The locating pass and `ALSParser` disagree about how many samples the set has, so an index
    /// means two different things in the two passes. Nothing is written.
    case locatorDisagreesWithParser(locator: Int, parser: Int)
    case sampleCountChanged(before: Int, after: Int)
    /// The gate. A site does not read back as what it was told to write — an edit landed in the
    /// wrong `FileRef`, or none at all. `index` is the position in `ALSDocument.sampleRefs`.
    case verificationFailed(index: Int, field: ALSFileRefField, expected: String, actual: String)
}

extension ALSFileRefSpliceError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .unknownSite(let index, let count):
            return "Sample reference \(index) does not exist; the set has \(count)."
        case .duplicateEdit(let index):
            return "Sample reference \(index) was given two edits."
        case .fieldNotPresent(let index, let field):
            return "Sample reference \(index) has no <\(field.elementName) Value=…> to rewrite."
        case .locatorDisagreesWithParser(let locator, let parser):
            return """
                The two passes disagree about this set: \(locator) sample references located, \
                \(parser) parsed. Nothing was rewritten.
                """
        case .sampleCountChanged(let before, let after):
            return "The rewrite changed the number of sample references from \(before) to \(after)."
        case .verificationFailed(let index, let field, let expected, let actual):
            return """
                Sample reference \(index) reads back with \(field.elementName) "\(actual)" after \
                the rewrite, but was told to write "\(expected)".
                """
        }
    }
}

/// Replaces the `Path`, `RelativePath` and `RelativePathType` values of chosen sample `FileRef`s
/// and leaves every other byte of the XML alone.
///
/// This is the riskiest code in the app (DESIGN.md §6.2), so it is built as a targeted byte edit:
/// `ALSFileRefLocator` says where the values are, the ranges are overwritten highest offset first
/// so an earlier range stays valid after a longer or shorter value lands after it, and the XML
/// declaration, element order, indentation, attribute quoting and line endings are never
/// re-serialised, only carried through.
///
/// **The gate.** Substituting the old values back and comparing with the original looks like a
/// proof and is not one: if site A is handed site B's value and vice versa, the reverse
/// substitution still reconstructs the original file byte for byte, because both are value
/// ranges. That failure — one sample repointed at another sample's audio — is the worst outcome
/// this feature has, and it is silent: the archive opens with the wrong sounds and nothing is
/// missing. So every splice ends by re-parsing the result with `ALSParser` and checking, for
/// every sample reference, that it reads back as what *that* site was told to write, throwing
/// `verificationFailed` otherwise. That check is not optional and there is no flag to skip it.
///
/// `rewrite` exists so the gate can be tested, for the same reason `ObjectStore`'s copier does: a
/// closed write path gives a test no way to cross-assign two edits, which would leave the
/// verification step decoration that could be deleted with every test still green.
public enum ALSFileRefSplicer {
    /// New bytes for one value range of the original XML.
    public struct Replacement: Sendable, Equatable {
        public var range: Range<Int>
        public var bytes: Data

        public init(range: Range<Int>, bytes: Data) {
            self.range = range
            self.bytes = bytes
        }
    }

    public typealias Rewriter = @Sendable (_ xml: Data, _ replacements: [Replacement]) -> Data

    /// Rewrites the decompressed XML of a set.
    public static func splice(
        xml: Data,
        edits: [ALSFileRefEdit],
        rewrite: Rewriter = ALSFileRefSplicer.rewriteHighestOffsetFirst
    ) throws -> Data {
        let before = try ALSParser.parse(xml: xml)
        let map = try ALSFileRefLocator.locate(xml: xml)
        guard map.sites.count == before.sampleRefs.count else {
            throw ALSFileRefSpliceError.locatorDisagreesWithParser(
                locator: map.sites.count, parser: before.sampleRefs.count)
        }

        var edited = Set<Int>()
        var replacements: [Replacement] = []
        for edit in edits {
            guard map.sites.indices.contains(edit.index) else {
                throw ALSFileRefSpliceError.unknownSite(index: edit.index, siteCount: map.sites.count)
            }
            guard edited.insert(edit.index).inserted else {
                throw ALSFileRefSpliceError.duplicateEdit(index: edit.index)
            }
            let site = map.sites[edit.index]
            for write in edit.writes {
                guard let value = site[write.field] else {
                    throw ALSFileRefSpliceError.fieldNotPresent(index: edit.index, field: write.field)
                }
                replacements.append(Replacement(
                    range: value.range,
                    bytes: Data(escape(write.text, quote: value.quote).utf8)))
            }
        }

        let spliced = rewrite(xml, replacements)
        try verify(spliced, against: before, wrote: edits)
        return spliced
    }

    /// Rewrites a whole `.als` file, keeping a gzipped set gzipped and a plain-XML one plain.
    ///
    /// `modificationTime` is a parameter rather than `Date()` so the output stays deterministic
    /// and testable; `ALSGzip` defaults it to RFC 1952's "no time available".
    public static func spliceSetFile(
        contents: Data,
        edits: [ALSFileRefEdit],
        modificationTime: Date? = nil,
        rewrite: Rewriter = ALSFileRefSplicer.rewriteHighestOffsetFirst
    ) throws -> Data {
        let wasCompressed = ALSGunzip.isGzip(contents)
        let xml = try ALSGunzip.decompressIfNeeded(contents)
        let spliced = try splice(xml: xml, edits: edits, rewrite: rewrite)
        return wasCompressed ? ALSGzip.compress(spliced, modificationTime: modificationTime) : spliced
    }

    /// The default rewriter. Applies the replacements highest offset first, so each range still
    /// describes the original bytes when its turn comes however much the ones after it moved.
    public static let rewriteHighestOffsetFirst: Rewriter = { xml, replacements in
        // Rebased to 0, matching the locator's offsets, in case the caller handed over a slice.
        var output = Data(xml)
        for replacement in replacements.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            let lower = output.startIndex + replacement.range.lowerBound
            let upper = output.startIndex + replacement.range.upperBound
            output.replaceSubrange(lower..<upper, with: replacement.bytes)
        }
        return output
    }

    // MARK: - The gate

    /// Re-parses the result and checks every sample reference against what it should now hold:
    /// the values `edits` asked for, and for every other site the values it already had.
    ///
    /// Comparing all of them, not only the edited ones, costs nothing and catches a replacement
    /// that landed in a neighbour as well as one that was cross-assigned.
    private static func verify(
        _ spliced: Data,
        against before: ALSDocument,
        wrote edits: [ALSFileRefEdit]
    ) throws {
        let after = try ALSParser.parse(xml: spliced)
        guard after.sampleRefs.count == before.sampleRefs.count else {
            throw ALSFileRefSpliceError.sampleCountChanged(
                before: before.sampleRefs.count, after: after.sampleRefs.count)
        }

        var expected = before.sampleRefs
        for edit in edits {
            guard expected.indices.contains(edit.index) else {
                throw ALSFileRefSpliceError.unknownSite(index: edit.index, siteCount: expected.count)
            }
            if let relativePathType = edit.relativePathType {
                expected[edit.index].relativePathType = relativePathType
            }
            if let relativePath = edit.relativePath {
                expected[edit.index].relativePath = relativePath
            }
            if let path = edit.path {
                expected[edit.index].path = path
            }
        }

        for index in expected.indices {
            let actual = after.sampleRefs[index]
            try require(
                .relativePathType, index,
                expected[index].relativePathType.map(String.init),
                actual.relativePathType.map(String.init))
            try require(.relativePath, index, expected[index].relativePath, actual.relativePath)
            try require(.path, index, expected[index].path, actual.path)
        }
    }

    private static func require(
        _ field: ALSFileRefField,
        _ index: Int,
        _ expected: String?,
        _ actual: String?
    ) throws {
        guard expected != actual else { return }
        throw ALSFileRefSpliceError.verificationFailed(
            index: index,
            field: field,
            expected: expected ?? "(absent)",
            actual: actual ?? "(absent)")
    }

    // MARK: - Escaping

    /// Escapes a value for an attribute wrapped in `quote`, mirroring `ALSFileRefLocator`'s decode.
    ///
    /// Only the quote actually in use is escaped, so a path containing an apostrophe passes
    /// through Live's double-quoted attributes unchanged rather than growing an `&apos;`. Literal
    /// CR, LF and TAB become character references because XML attribute-value normalisation hands
    /// a literal one back as a space — and writing a value the parser does not return is precisely
    /// what the gate refuses to ship.
    static func escape(_ value: String, quote: ALSAttributeQuote) -> String {
        var escaped = ""
        escaped.reserveCapacity(value.utf8.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\"": escaped += quote == .double ? "&quot;" : "\""
            case "'": escaped += quote == .single ? "&apos;" : "'"
            case "\r": escaped += "&#xD;"
            case "\n": escaped += "&#xA;"
            case "\t": escaped += "&#x9;"
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }
}
