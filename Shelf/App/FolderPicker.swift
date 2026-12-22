import AppKit
import Foundation

/// The one place an open panel is configured, so every "Add folder…" in the app behaves the
/// same. Shelf only ever reads these folders (DESIGN.md §1).
@MainActor
enum FolderPicker {
    static func chooseFolder(
        title: String = "Choose a folder",
        message: String,
        prompt: String = "Add folder",
        startingAt suggestion: URL? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.message = message
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.showsHiddenFiles = false
        if let suggestion, FileManager.default.fileExists(atPath: suggestion.path) {
            panel.directoryURL = suggestion
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func revealInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
