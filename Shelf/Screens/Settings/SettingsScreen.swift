import ShelfCore
import SwiftUI

/// The Settings screen (DESIGN.md §3.5).
///
/// A real grouped `Form` rather than a port of the mockup's cards: this is the one screen where
/// macOS has a strong convention, and `Toggle`, `Picker` and `LabeledContent` give keyboard
/// focus, VoiceOver and the right control metrics for free.
///
/// Connected accounts (SoundCloud) arrived in Phase 3; the rest are Phase 1.
struct SettingsScreen: View {
    @Environment(AppModel.self) private var model

    @State private var section: SettingsSection? = .libraryFolders
    /// Owned by the window, not by this screen: a preference that steers playback has to outlive
    /// the screen that sets it (GitHub #70).
    @Environment(SettingsModel.self) private var settings

    var body: some View {
        HStack(spacing: 0) {
            SettingsNavList(selection: $section)
            Divider().overlay(ShelfColor.border)
            pane
        }
        .frame(maxWidth: ShelfMetrics.Width.settingsColumn)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShelfColor.background)
    }

    @ViewBuilder
    private var pane: some View {
        if settings.isLoaded {
            Form {
                groups
                if let failure = settings.writeFailure {
                    Section {
                        ShelfBanner(.danger, message: failure, onDismiss: settings.dismissWriteFailure)
                    }
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .textCase(nil)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var groups: some View {
        switch section ?? .libraryFolders {
        case .libraryFolders:
            LibraryFoldersSettings(settings: settings)
        case .bouncesAndAudio:
            BouncesAudioSettings(settings: settings)
        case .statusesAndTags:
            StatusesTagsSettings()
        case .abletonLive:
            AbletonLiveSettings()
        case .connectedAccounts:
            ConnectedAccountsSettings(database: model.database)
        case .dataAndPrivacy:
            DataPrivacySettings()
        }
    }
}

#Preview("Settings") {
    SettingsPreviewHost()
        .shelfTheme()
        .frame(width: 1_060, height: 720)
}

private struct SettingsPreviewHost: View {
    @State private var model = SettingsPreviewHost.makeModel()
    /// The window owns this in the real app (`RootView`), so the preview has to stand in for the
    /// window and load it.
    @State private var settings = SettingsModel()

    var body: some View {
        Group {
            if let model {
                SettingsScreen()
                    .environment(model)
                    .environment(settings)
                    .task { await settings.load(from: model.database) }
            } else {
                Text("Could not open a preview database.")
            }
        }
    }

    /// A throwaway database in the temp folder: previews never touch the real library file.
    private static func makeModel() -> AppModel? {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-settings-preview-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("library.db", isDirectory: false)
        guard let database = try? ShelfDatabase(fileURL: url) else { return nil }
        return AppModel.preview(
            libraryFolders: [LibraryFolderRecord(id: 1, path: AppModel.defaultLibraryURL.path)],
            database: database)
    }
}
