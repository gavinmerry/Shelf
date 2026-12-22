import Foundation

/// Supplies the resolved locations of the samples one `.als` references.
///
/// Deliberately tiny: it is the seam between project discovery and the `.als` parser, so neither
/// has to know the other's types.
public protocol SetSampleReferenceProviding: Sendable {
    /// Absolute locations of every sample the set at `url` refers to, already resolved.
    /// Unresolvable (missing) samples may be omitted.
    func referencedSampleURLs(forSetAt url: URL) throws -> [URL]
}
