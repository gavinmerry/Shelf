import Foundation

public enum ShelfStoreError: Error, Equatable, Sendable {
    case upsertReturnedNoRow(table: String)
    case unknownProject(id: Int64)
    case unknownTodo(id: Int64)
    case unknownBounce(id: Int64)
    case invalidPeaksHash(String)
    case settingsValueNotDecodable(key: String)
    case unknownDestination(id: Int64)
    /// Another live destination already writes its `Shelf Backups/` store to this folder.
    case destinationPathInUse(path: String)
    case unknownBackupIdentity(backupID: String)
    case unknownSnapshot(id: Int64)
    case unknownNotePin(id: Int64)
    case unknownSoundCloudUpload(bounceHash: String)
}
