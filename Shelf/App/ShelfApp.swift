import ShelfCore
import SwiftUI

@main
struct ShelfApp: App {
    @NSApplicationDelegateAdaptor(ShelfAppDelegate.self) private var appDelegate
    @State private var startup = AppStartup()

    var body: some Scene {
        WindowGroup(AppInfo.name, id: ShelfWindowID.main) {
            Group {
                if let model = startup.model {
                    RootView()
                        .environment(model)
                } else {
                    StartupFailureView(
                        message: startup.failureMessage ?? "Unknown error",
                        databasePath: startup.databasePath,
                        onRetry: startup.retry)
                }
            }
            .shelfTheme()
            .onAppear {
                appDelegate.willTerminate = { await startup.model?.shutDown() }
            }
        }
        // Wide enough for the Library's full layout, which needs 1644pt — the old 1320 was less
        // than its own design asked for, so the detail panel was clipped from the first launch
        // (GitHub #2). macOS shrinks a default size to fit the screen, so on a laptop narrower
        // than this the window simply opens in the collapsed arrangement, which is the point.
        .defaultSize(width: LibraryLayout.preferredWindowWidth, height: 860)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { ShelfCommands(startup: startup) }

        MenuBarExtra(AppInfo.name, systemImage: "square.stack.3d.up") {
            ShelfMenuBarContent(startup: startup)
        }
    }
}
