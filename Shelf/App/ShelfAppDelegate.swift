import AppKit

/// Closing the window must not quit Shelf: it carries on watching folders from the menu bar
/// (DESIGN.md §2). `LSUIElement` stays false, so the Dock icon and the main window remain.
@MainActor
final class ShelfAppDelegate: NSObject, NSApplicationDelegate {
    /// Set by `ShelfApp` once the model exists. Gives the watcher a chance to store its
    /// resume token so the next launch replays changes instead of doing a cold scan.
    var willTerminate: (() async -> Void)?

    /// UI tests set this to drive the Library's narrow layout on a wide screen.
    ///
    /// A test cannot resize a window by itself: XCUITest has no resize API, and synthesising a
    /// drag on the resize corner moves nothing. Without this hook the narrow layout could only
    /// be exercised on a machine whose screen is small enough — which is exactly how it went
    /// untested until a GitHub runner found it (#2). The window's own 1000pt minimum still
    /// applies, so the narrowest a test can ask for is the narrowest a user can drag to.
    static let windowWidthOverrideKey = "SHELF_WINDOW_WIDTH"

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyWindowWidthOverride()
    }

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

    private func applyWindowWidthOverride() {
        guard let value = ProcessInfo.processInfo.environment[Self.windowWidthOverrideKey],
              let width = Double(value), width > 0
        else { return }

        // SwiftUI builds the scene after this notification, so the window is not there yet.
        // Trying again on the next turns of the run loop costs nothing and avoids guessing at
        // how long the first frame takes on a loaded machine.
        resizeMainWindow(to: width, attemptsLeft: 20)
    }

    private func resizeMainWindow(to width: Double, attemptsLeft: Int) {
        guard attemptsLeft > 0 else { return }
        guard let window = NSApplication.shared.windows.first(where: {
            $0.identifier?.rawValue.hasPrefix(ShelfWindowID.main) == true
        }) else {
            DispatchQueue.main.async { [self] in
                resizeMainWindow(to: width, attemptsLeft: attemptsLeft - 1)
            }
            return
        }
        var frame = window.frame
        frame.size.width = width
        window.setFrame(frame, display: true)
    }
}
