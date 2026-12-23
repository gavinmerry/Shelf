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
    /// The front window's transport, published by `RootView`. Nil when no window is open, which
    /// is what disables the Playback menu rather than letting it act on nothing.
    @FocusedValue(\.bouncePlayer) private var player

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

        CommandGroup(after: .textEditing) {
            Button("Find") { startup.model?.focusSearch() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(startup.model == nil)
        }

        // Deliberately **no bare-key shortcuts here**, even though these are exactly the actions
        // Space and the arrows perform (#8). `NSMenu` matches a key equivalent before the focused
        // view sees the event, so a Play/Pause item bound to Space would take the space out of
        // every search box and to-do note in the app. The keys are bound in
        // `ShelfKeyboardShortcuts`, where the focus system decides whether anything nearer wants
        // them first; the menu exists so the actions are discoverable and clickable.
        CommandMenu("Playback") {
            Button(player?.isPlaying == true ? "Pause" : "Play") { player?.togglePlayPause() }
                .disabled(player?.currentBounce == nil)

            Divider()

            Button("Back \(Int(ShelfKeyboard.seekSeconds)) Seconds") {
                seek(by: -ShelfKeyboard.seekSeconds)
            }
            .disabled(player?.currentBounce == nil)

            Button("Forward \(Int(ShelfKeyboard.seekSeconds)) Seconds") {
                seek(by: ShelfKeyboard.seekSeconds)
            }
            .disabled(player?.currentBounce == nil)

            Button("Jump to Start") { player?.seek(to: 0) }
                .disabled(player?.currentBounce == nil)
        }

        CommandMenu("Library") {
            Button("Rescan") { startup.model?.rescan() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(startup.model?.canScan != true)

            Button("Stop Scanning") { startup.model?.cancelScan() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(startup.model?.scan.isRunning != true)

            Divider()

            Button("Show Library File in Finder") {
                if let path = startup.databasePath {
                    FolderPicker.revealInFinder(path)
                }
            }
            .disabled(startup.databasePath == nil)
        }
    }

    private func seek(by delta: TimeInterval) {
        guard let player else { return }
        player.seek(to: max(0, player.position + delta))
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
