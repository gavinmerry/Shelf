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
        .defaultSize(width: 1320, height: 860)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands { ShelfCommands(startup: startup) }

        MenuBarExtra(AppInfo.name, systemImage: "square.stack.3d.up") {
            ShelfMenuBarContent(startup: startup)
        }
    }
}
