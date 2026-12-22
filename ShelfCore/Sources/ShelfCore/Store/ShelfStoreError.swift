import Foundation

public enum ShelfStoreError: Error, Equatable, Sendable {
    case upsertReturnedNoRow(table: String)
    case unknownProject(id: Int64)
    case unknownTodo(id: Int64)
    case unknownBounce(id: Int64)
    case invalidPeaksHash(String)
    case settingsValueNotDecodable(key: String)
}
