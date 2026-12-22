import Foundation
import Observation
import ShelfCore

/// Opens the database once, at launch, and hands the window either a model or a reason why
/// there isn't one. Opening SQLite is fast; everything slow happens later and off the main
/// actor.
@MainActor
@Observable
final class AppStartup {
    private(set) var model: AppModel?
    private(set) var failureMessage: String?
    private(set) var databasePath: String?

    init() {
        open()
    }

    func retry() {
        guard model == nil else { return }
        open()
    }

    /// UI tests set this so they run against a throwaway database. Without it they would edit
    /// the real notes, tags and ratings, which are the one thing a rescan cannot rebuild.
    static let databasePathOverrideKey = "SHELF_DATABASE_PATH"

    /// UI tests set this to a throwaway copy of a project tree, so they exercise a real library
    /// without touching the user's. Only honoured alongside a database override, and only when
    /// that database has no folders yet, so it can never alter a real install.
    static let libraryFolderOverrideKey = "SHELF_LIBRARY_FOLDER"

    private func open() {
        do {
            let database = try Self.openOverriddenDatabase() ?? ShelfDatabase.openDefault()
            databasePath = database.path
            failureMessage = nil
            model = AppModel(
                database: database,
                indexer: LibraryIndexerFactory.make(database: database))
        } catch {
            model = nil
            databasePath = try? ShelfDatabase.defaultFileURL().path
            failureMessage = error.localizedDescription
        }
    }

    private static func openOverriddenDatabase() throws -> ShelfDatabase? {
        guard let path = ProcessInfo.processInfo.environment[databasePathOverrideKey],
              !path.isEmpty
        else { return nil }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try ShelfDatabase(fileURL: url)
        seedLibraryFolderIfRequested(database)
        return database
    }

    private static func seedLibraryFolderIfRequested(_ database: ShelfDatabase) {
        guard let folder = ProcessInfo.processInfo.environment[libraryFolderOverrideKey],
              !folder.isEmpty
        else { return }
        let semaphore = DispatchSemaphore(value: 0)
        // Detached deliberately: this runs during a @MainActor init and then blocks the main
        // actor on the semaphore, so an inheriting Task would deadlock before the first frame.
        Task.detached {
            defer { semaphore.signal() }
            guard let existing = try? await database.library.libraryFolders(), existing.isEmpty
            else { return }
            _ = try? await database.library.addLibraryFolder(path: folder)
        }
        semaphore.wait()
    }
}
