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
    /// One backup runner for the whole window, for the same reason: a run started from the
    /// project page must not be abandoned by navigating away from it.
    @State private var backups = BackupRunner()
    /// And the preferences, which used to live inside `SettingsScreen` as `@State` — so they did
    /// not exist until Settings was opened, and the output device the user chose there reached
    /// nothing at all (GitHub #70). The player is a window-wide thing; the preferences that steer
    /// it have to be too.
    @State private var settings = SettingsModel()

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

            backupBanner

            content
                .environment(player)
                .environment(analysisStore)
                .environment(backups)
                .environment(settings)
                // Applied on arrival as well as on change, so the device chosen in a previous
                // session is in force before the first bounce plays rather than after the first
                // edit. `BouncePlayer` ignores a selection equal to the one it already has.
                .onChange(of: settings.outputSelection, initial: true) { _, selection in
                    player.outputSelection = selection
                }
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
        // The full layout needs `LibraryLayout.fullLayoutMinimumWidth` — 1644pt, which is more than
        // the 1320 Shelf used to open at, so its own designed layout never fitted the default
        // window (GitHub #2). `minWidth` stays where it was: below the breakpoint the Library
        // collapses deliberately now rather than being clipped, so a narrow window is a supported
        // shape rather than a broken one.
        .frame(minWidth: 1000, minHeight: 640)
        .background(ShelfColor.background)
        .toolbar { toolbar }
        .task { await model.start() }
        .task { await settings.load(from: model.database) }
        // The runner needs the model's database, which `@State` cannot reach at init.
        .task { backups.configure(database: model.database) }
        .animation(.default, value: model.scan.isRunning)
    }

    /// What a run is doing, and what it did. Sits with the other window-wide banners rather than
    /// in a screen: a run started from the project page keeps reporting after navigating away.
    @ViewBuilder
    private var backupBanner: some View {
        if backups.isRunning {
            ShelfBanner(
                .info,
                title: backups.statusText ?? "Backing up\(ShelfGlyph.ellipsis)",
                message: "Shelf is copying to every destination set to take backups. Your projects are only read.") {
                    Button("Stop") { backups.cancel() }
                        .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.tinyButton))
                }
                .padding(ShelfMetrics.Padding.screen)
        } else if let failure = backups.startFailure {
            ShelfBanner(.warning, title: "Nothing was backed up", message: failure) {
                Button("Backups & health") { model.show(.backupsAndHealth) }
                    .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.tinyButton))
                Button("Dismiss") { backups.dismissSummary() }
                    .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.tinyButton))
            }
            .padding(ShelfMetrics.Padding.screen)
        } else if let summary = backups.lastSummary {
            ShelfBanner(
                // Quiet when it worked (principle 7): only missing samples and missing plugins
                // get to be loud, and a backup that did what it was asked is not news.
                summary.isClean ? .info : .danger,
                title: BackupText.summaryTitle(summary),
                message: BackupText.summaryMessage(summary)) {
                    Button("Dismiss") { backups.dismissSummary() }
                        .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.tinyButton))
                }
                .padding(ShelfMetrics.Padding.screen)
        }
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

    /// Only on the Library, and only when the window is too narrow for the panel to be on anyway.
    /// On every other screen there is no panel for it to act on.
    private var showsDetailPanelToggle: Bool {
        model.selectedTab == .library && model.openProjectID == nil && model.libraryIsNarrow
    }

    /// The Library measures its own width, so the toolbar can only follow it there. Everywhere
    /// else search stays where it has always been.
    private var showsSearchInFilterBar: Bool {
        model.selectedTab == .library
            && model.openProjectID == nil
            && LibraryLayout.movesSearchToFilterBar(contentWidth: model.libraryContentWidth)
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

        // Search leaves the toolbar on a narrow window and reappears in the filter bar, where it
        // is always visible — rather than folding into macOS's `»` overflow menu, which is two
        // clicks away from the control this screen uses most (GitHub #2).
        if !showsSearchInFilterBar {
            ToolbarItem(placement: .principal) {
                ShelfSearchField(
                    text: $model.searchText,
                    prompt: "Search projects, plugins, samples, notes\(ShelfGlyph.ellipsis)",
                    focusRequests: model.searchFocusRequests)
                .frame(minWidth: 240, idealWidth: 340, maxWidth: 420)
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if showsDetailPanelToggle {
                Button {
                    model.showsDetailPanelWhenNarrow.toggle()
                } label: {
                    Label(
                        model.showsDetailPanelWhenNarrow ? "Hide details" : "Show details",
                        systemImage: "sidebar.right")
                }
                .help(model.showsDetailPanelWhenNarrow
                    ? "Hide the project details and give the table the width back"
                    : "Show the project details beside the table")
            }
            IndexingFailuresButton()
            ScanToolbarStatus()
            Button {
                backups.backUpEveryProject()
            } label: {
                // "Back up N changed" once the facts are in, as the mockup draws it (DESIGN.md
                // §3.1, GitHub #59). Plain "Back up" until then, and when nothing has changed:
                // the button still works — a manual run is deliberately unfiltered — so offering
                // "Back up 0 changed" would read as a disabled button that is not.
                Label(
                    model.changedProjectCount.map { $0 > 0 ? "Back up \($0) changed" : "Back up" }
                        ?? "Back up",
                    systemImage: "externaldrive.badge.timemachine")
            }
            .buttonStyle(.shelf(.primary))
            .disabled(backups.isRunning || !backups.isReady || model.projects.isEmpty)
            .help(model.projects.isEmpty
                ? "There are no projects to back up yet"
                : "Copy every project to each destination set to take backups")
        }
    }
}
