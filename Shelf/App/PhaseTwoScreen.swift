import SwiftUI

/// Backups & health and Archive are top-level navigation from day one (DESIGN.md §3) but are
/// built in Phase 2 (§10). They say exactly that rather than showing an empty table or
/// invented data.
struct PhaseTwoScreen: View {
    let tab: ShelfTab

    var body: some View {
        EmptyStateView(
            symbol: tab.symbol,
            title: title,
            message: message)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ShelfColor.background)
    }

    private var title: String {
        switch tab {
        case .backupsAndHealth: "Backups & health arrive in Phase 2"
        case .archive: "Archive arrives in Phase 2"
        default: "\(tab.title) arrives in Phase 2"
        }
    }

    private var message: String {
        switch tab {
        case .backupsAndHealth:
            "This is where backup destinations, rules, retention and per-project snapshots will "
                + "live, along with the project health cards. Nothing is copied anywhere yet: "
                + "Shelf only reads your projects today."
        case .archive:
            "This is where the ready-to-archive queue, the five-step archive wizard and the "
                + "archived list will live. No project has been archived, and no set has been "
                + "rewritten."
        default:
            "Not built yet."
        }
    }
}

#Preview("Phase 2") {
    VStack(spacing: 0) {
        PhaseTwoScreen(tab: .backupsAndHealth)
        ShelfDivider()
        PhaseTwoScreen(tab: .archive)
    }
    .shelfTheme()
    .frame(width: 720, height: 640)
}
