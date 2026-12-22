import Foundation
import GRDB

/// Records in this package spell their columns out in `CodingKeys` rather than relying on a
/// name-conversion strategy: the schema (DESIGN.md §9) is snake_case, Swift is camelCase, and
/// acronyms like `parsedJSON` or `projectID` do not survive an automatic round trip.
public protocol ShelfRecord: Codable, Sendable, FetchableRecord, MutablePersistableRecord {}
