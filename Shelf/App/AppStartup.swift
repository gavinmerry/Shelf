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

    private func open() {
        do {
            let database = try ShelfDatabase.openDefault()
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
}
