import AppKit

/// Closing the window must not quit Shelf: it carries on watching folders from the menu bar
/// (DESIGN.md §2). `LSUIElement` stays false, so the Dock icon and the main window remain.
@MainActor
final class ShelfAppDelegate: NSObject, NSApplicationDelegate {
    /// Set by `ShelfApp` once the model exists. Gives the watcher a chance to store its
    /// resume token so the next launch replays changes instead of doing a cold scan.
    var willTerminate: (() async -> Void)?

    nonisolated func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let willTerminate else { return .terminateNow }
        self.willTerminate = nil
        Task { @MainActor in
            await willTerminate()
            NSApplication.shared.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
