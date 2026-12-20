import ShelfCore
import SwiftUI

/// Shelf keeps running when the window is closed so it can keep watching library folders, and
/// later back up when Live quits (DESIGN.md §2). The menu bar item is what proves it is still
/// there and gives a way back in.
struct ShelfMenuBarContent: View {
    let startup: AppStartup

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let model = startup.model {
            Text(summaryLine(model))

            if model.scan.isBusy {
                Text(model.scan.statusText)
                Button("Stop Scanning") { model.cancelScan() }
            } else {
                Button("Rescan") { model.rescan() }
                    .disabled(!model.canScan)
            }

            Divider()

            Button("Open \(AppInfo.name)") { open(tab: nil, model: model) }
            Button("Settings\(ShelfGlyph.ellipsis)") { open(tab: .settings, model: model) }
        } else {
            Text("Shelf could not open its library file")
            Button("Open \(AppInfo.name)") { openWindow(id: ShelfWindowID.main) }
        }

        Divider()

        Button("Quit \(AppInfo.name)") { NSApplication.shared.terminate(nil) }
            .keyboardShortcut("q", modifiers: .command)
    }

    private func summaryLine(_ model: AppModel) -> String {
        guard model.isLoaded else { return "Loading\(ShelfGlyph.ellipsis)" }
        guard !model.libraryFolders.isEmpty else { return "No library folder yet" }

        var parts = ["\(ShelfFormat.count(model.projectCount)) projects"]
        let missing = model.missingSampleProjectIDs.count
        if missing > 0 {
            parts.append("\(ShelfFormat.count(missing)) with missing samples")
        }
        return ShelfFormat.joined(parts)
    }

    private func open(tab: ShelfTab?, model: AppModel) {
        openWindow(id: ShelfWindowID.main)
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let tab { model.show(tab) }
    }
}
