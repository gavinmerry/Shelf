import ShelfCore
import SwiftUI

/// The window: shared chrome at the top, one screen below it.
///
/// Every screen hangs off `AppModel` in the environment. The first-run state and the
/// project-page route are resolved here so no screen has to deal with "there is no library
/// yet" or "we are showing a project instead of the table".
struct RootView: View {
    @Environment(AppModel.self) private var model

    /// One player for the whole window, so playback survives moving between screens.
    @State private var player = BouncePlayer()
    @State private var analysisStore = BounceAnalysisStore()

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            ScanProgressBar(scan: model.scan)

            if let failure = model.loadFailure {
                ShelfBanner(
                    .danger,
                    title: "Shelf could not read its library file",
                    message: failure) {
                        Button("Try again") { Task { await model.reload() } }
                            .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.tinyButton))
                    }
                    .padding(ShelfMetrics.Padding.screen)
            }

            content
                .environment(player)
                .environment(analysisStore)
                // Lets the player read an analysis the indexer already stored, instead of
                // measuring the file again every time play is pressed.
                .task { analysisStore.connect(to: StoredBounceAnalysisLoader(store: model.database.library)) }
                // The transport belongs to the window, not to a screen. Hung off the Library it
                // went away the moment a project page or Settings replaced that screen, leaving
                // the audio playing with nothing to pause it. Inside the `.environment` calls so
                // the bar is in the same scope as everything else that reads the player.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if player.currentBounce != nil {
                        BouncePlayerBar(player: player, store: analysisStore)
                    }
                }
                // Space, /, Escape, the arrows and Return, once for the whole window (#8). Applied
                // here rather than per screen for the same reason as the bar above: these act on
                // the window's transport, and a per-screen copy would work on the Library and
                // silently not in Settings.
                .shelfKeyboardShortcuts(model: model, player: player)
        }
        // Lets the menu bar's Playback items reach this window's transport. A scene value rather
        // than a global: the player belongs to the window, and a second window would have its own.
        .focusedSceneValue(\.bouncePlayer, player)
        .frame(minWidth: 1000, minHeight: 640)
        .background(ShelfColor.background)
        .toolbar { toolbar }
        .task { await model.start() }
        .animation(.default, value: model.scan.isRunning)
    }

    @ViewBuilder
    private var content: some View {
        if !model.isLoaded {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch model.selectedTab {
            case .library:
                if model.needsFirstRunSetup {
                    FirstRunView()
                } else if model.openProjectID != nil {
                    ProjectTabContent()
                } else {
                    LibraryTabContent()
                }
            case .backupsAndHealth:
                BackupsTabContent()
            case .plugins:
                PluginsTabContent()
            case .archive:
                ArchiveTabContent()
            case .settings:
                SettingsTabContent()
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var model = model

        ToolbarItem(placement: .navigation) {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                ShelfBrandMark()
                Text(AppInfo.name).shelfFont(.wordmark)
            }
            .accessibilityHidden(true)
        }

        ToolbarItem(placement: .navigation) {
            ShelfNavBar(selection: $model.selectedTab)
        }

        ToolbarItem(placement: .principal) {
            ShelfSearchField(
                text: $model.searchText,
                prompt: "Search projects, plugins, samples, notes\(ShelfGlyph.ellipsis)",
                focusRequests: model.searchFocusRequests)
            .frame(minWidth: 240, idealWidth: 340, maxWidth: 420)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            IndexingFailuresButton()
            ScanToolbarStatus()
            Button {
                model.show(.backupsAndHealth)
            } label: {
                Label("Back up", systemImage: "externaldrive.badge.timemachine")
            }
            .buttonStyle(.shelf(.primary))
            .disabled(true)
            .help("Backing up changed projects arrives in Phase 2")
        }
    }
}
