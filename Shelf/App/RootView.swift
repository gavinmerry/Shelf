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

    /// Measured here because it is the window, and handed down the environment: both the
    /// toolbar and the Library change shape when there is not enough of it (#2).
    @State private var windowWidth: CGFloat = 0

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
                .environment(\.shelfWindowWidth, windowWidth)
                // Lets the player read an analysis the indexer already stored, instead of
                // measuring the file again every time play is pressed.
                .task { analysisStore.connect(to: StoredBounceAnalysisLoader(store: model.database.library)) }
        }
        .frame(minWidth: 1000, minHeight: 640)
        .background(ShelfColor.background)
        .background {
            // Reading the width in `onChange` rather than straight out of the proxy keeps the
            // write out of the layout pass, which SwiftUI would otherwise complain about.
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size.width, initial: true) { _, width in
                        windowWidth = width
                    }
            }
        }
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

    /// The same breakpoint the Library uses, so the window changes shape once rather than twice.
    private var isNarrow: Bool {
        LibraryLayout(width: windowWidth, isPanelRevealed: false).isNarrow
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        @Bindable var model = model

        ToolbarItem(placement: .navigation) {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                ShelfBrandMark()
                // The wordmark is the first thing to go when the window is narrow. Everything
                // else up here is a control; spending 60pt on the app's own name is what
                // pushed Back up into the overflow menu on a 1000pt window (#2).
                if !isNarrow {
                    Text(AppInfo.name).shelfFont(.wordmark)
                }
            }
            .accessibilityHidden(true)
        }

        ToolbarItem(placement: .navigation) {
            ShelfNavBar(selection: $model.selectedTab)
        }

        ToolbarItem(placement: .principal) {
            ShelfSearchField(
                text: $model.searchText,
                prompt: "Search projects, plugins, samples, notes\(ShelfGlyph.ellipsis)")
            // The floor is what the toolbar gets to squeeze it to before macOS gives up and
            // starts hiding items; 340 is still what it takes when there is room for it.
            .frame(minWidth: isNarrow ? 170 : 240, idealWidth: 340, maxWidth: 420)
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
