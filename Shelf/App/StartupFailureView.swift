import SwiftUI

/// Shown instead of the window's contents when the library file could not be opened. Without
/// it there is nowhere for notes, tags and ratings to live, so this is a dead end rather than
/// a degraded mode — but it names the file and offers to show it in the Finder.
struct StartupFailureView: View {
    let message: String
    let databasePath: String?
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: ShelfMetrics.Spacing.l) {
            EmptyStateView(
                symbol: "exclamationmark.triangle",
                title: "Shelf could not open its library file",
                message: message,
                actionTitle: "Try again",
                action: onRetry)

            if let databasePath {
                VStack(spacing: ShelfMetrics.Spacing.s) {
                    ShelfPathLabel(databasePath)
                    Button("Show in Finder") { FolderPicker.revealInFinder(databasePath) }
                        .buttonStyle(.shelfLink)
                }
                .padding(.bottom, ShelfMetrics.Padding.screen)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShelfColor.background)
    }
}

#Preview("Startup failure") {
    StartupFailureView(
        message: "disk I/O error",
        databasePath: "~/Library/Application Support/Shelf/library.db",
        onRetry: {})
    .shelfTheme()
    .frame(width: 640, height: 480)
}
