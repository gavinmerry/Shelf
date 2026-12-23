import ShelfCore
import SwiftUI

enum ShelfWindowID {
    static let main = "shelf.main"
}

/// Menu-bar commands.
///
/// ⌘, is bound here instead of to a `Settings` scene. DESIGN.md §3 makes Settings one of the
/// five top-level sections, and a separate settings window would mean two surfaces for the
/// same preferences — one of them always the stale one. Replacing the standard app-settings
/// group keeps the shortcut macOS users expect and sends it to the real Settings tab.
struct ShelfCommands: Commands {
    let startup: AppStartup

    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings\(ShelfGlyph.ellipsis)") { show(.settings) }
                .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("Add Library Folder\(ShelfGlyph.ellipsis)") { addLibraryFolder() }
                .keyboardShortcut("n", modifiers: .command)
        }

        CommandGroup(before: .toolbar) {
            ForEach(ShelfTab.allCases) { tab in
                Button(tab.title) { show(tab) }
                    .keyboardShortcut(KeyEquivalent(tab.keyboardShortcut), modifiers: .command)
            }
            Divider()
        }

        CommandMenu("Library") {
            Button("Rescan") { startup.model?.rescan() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(startup.model?.canScan != true)

            Button("Stop Scanning") { startup.model?.cancelScan() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(startup.model?.scan.isRunning != true)

            Divider()

            // The only way to the detail panel that does not need a mouse. On a narrow window
            // the panel is not on screen at all, so without this its notes, tags and rating
            // would be keyboard-unreachable (#2).
            Button("Show Details") { startup.model?.toggleDetailPanel() }
                .keyboardShortcut("i", modifiers: [.command, .option])

            Divider()

            Button("Show Library File in Finder") {
                if let path = startup.databasePath {
                    FolderPicker.revealInFinder(path)
                }
            }
            .disabled(startup.databasePath == nil)
        }
    }

    private func show(_ tab: ShelfTab) {
        openWindow(id: ShelfWindowID.main)
        NSApplication.shared.activate(ignoringOtherApps: true)
        startup.model?.show(tab)
    }

    private func addLibraryFolder() {
        guard let model = startup.model else { return }
        openWindow(id: ShelfWindowID.main)
        NSApplication.shared.activate(ignoringOtherApps: true)
        guard let url = FolderPicker.chooseFolder(
            title: "Add a library folder",
            message: "Choose the folder that holds your Live projects. Shelf only reads it.",
            startingAt: AppModel.defaultLibraryURL)
        else { return }
        Task { await model.addLibraryFolder(url) }
    }
}
