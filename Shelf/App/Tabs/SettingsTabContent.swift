import SwiftUI

/// Seam for the Settings screen (DESIGN.md §3.5). Settings is a tab, not a separate window
/// scene; `ShelfCommands` points ⌘, here.
struct SettingsTabContent: View {
    var body: some View {
        SettingsScreen()
    }
}
