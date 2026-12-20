import SwiftUI

/// Shown in place of the library table while no library folder is configured. An empty table
/// would read as "you have no projects"; the truth is that Shelf has not been pointed anywhere
/// yet. Settings stays reachable, so this never traps the user.
struct FirstRunView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        EmptyStateView(
            symbol: "folder.badge.plus",
            title: "Point Shelf at your Live projects",
            message: message,
            actionTitle: "Add folder\(ShelfGlyph.ellipsis)",
            action: addFolder)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShelfColor.background)
    }

    private var message: String {
        let base = model.defaultLibraryFolderExists
            ? "Most Live projects live in ~/Music/Ableton, which is where this starts."
            : "Choose the folder that holds your Live projects."
        return base + " Shelf only reads it \(ShelfGlyph.emDash) nothing moves, and nothing is "
            + "written into your project folders."
    }

    private func addFolder() {
        guard let url = FolderPicker.chooseFolder(
            title: "Add a library folder",
            message: "Choose the folder that holds your Live projects. Shelf only reads it.",
            startingAt: AppModel.defaultLibraryURL)
        else { return }
        Task { await model.addLibraryFolder(url) }
    }
}
