import SwiftUI

/// Settings → Ableton Live (DESIGN.md §3.5).
///
/// Shelf hands a `.als` to `NSWorkspace`, so macOS picks the app. Until opening is routed
/// through Shelf there is nothing for a choice here to change, so the popup shows what really
/// happens and stays read-only rather than storing a preference nothing reads.
struct AbletonLiveSettings: View {
    @State private var installed: [LiveApplication] = []
    @State private var defaultHandler: LiveApplication?

    var body: some View {
        Section {
            openWithRow
            countTimeRow
        } header: {
            ShelfSectionHeader("Ableton Live")
        }
        .onAppear(perform: discover)
    }

    private var openWithRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Picker("Open sets with", selection: .constant(defaultHandler?.id)) {
                Text(installed.isEmpty ? "No copy of Live found on this Mac" : "No default app for .als")
                    .tag(String?.none)
                ForEach(installed) { app in
                    Text(app.displayName).tag(String?.some(app.id))
                }
            }
            .pickerStyle(.menu)
            .frame(maxWidth: 360, alignment: .leading)
            .disabled(true)
            .help("Shelf hands sets to macOS, which opens them with your default app for .als.")

            SettingsNotYetNote(text: openWithNote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var openWithNote: String {
        let found = installed.isEmpty
            ? "No copy of Live was found in your Applications folders."
            : "Found \(ShelfFormat.count(installed.count)) on this Mac."
        return found + " Shelf opens a set by handing it to macOS, which uses your default app "
            + "for .als, so picking a specific copy here would not change anything yet."
    }

    private var countTimeRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Toggle("Count time spent in Live per project", isOn: .constant(false))
                .disabled(true)
                .help("Needs a reliable way to know which set is open.")
            SettingsNotYetNote(
                text: "Knowing which set is open means reading Live\(ShelfGlyph.apostrophe)s window "
                    + "title through Accessibility. DESIGN.md §11 lists it as unreliable, so it is "
                    + "not built.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func discover() {
        var apps = LiveApplications.installed()
        let handler = LiveApplications.defaultHandler()
        if let handler, !apps.contains(where: { $0.id == handler.id }) {
            apps.append(handler)
        }
        installed = apps
        defaultHandler = handler
    }
}

#Preview("Ableton Live") {
    Form {
        AbletonLiveSettings()
    }
    .formStyle(.grouped)
    .toggleStyle(.switch)
    .scrollContentBackground(.hidden)
    .shelfTheme()
    .frame(width: 640, height: 320)
}
