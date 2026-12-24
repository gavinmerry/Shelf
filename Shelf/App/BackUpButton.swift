import SwiftUI

/// The **Back up** action, in one place because it lives in two (GitHub #78).
///
/// On a wide window it is a toolbar item; on a narrow one the toolbar folds its trailing group
/// into a `»` overflow menu, so it moves into the Library's filter bar instead. Both call sites
/// need the same label, the same disabled rule and the same help text, and the obvious way of
/// doing that — writing it twice — is the obvious way of having them drift.
struct BackUpButton: View {
    /// Handed in rather than read from the environment, both of them.
    ///
    /// One of its two homes is the **window toolbar**, which is not inside the view hierarchy
    /// `RootView` attaches its `.environment(_:)` calls to — so an `@Environment(BackupRunner.self)`
    /// lookup there finds nothing and SwiftUI traps at launch: *No Observable object of type
    /// BackupRunner found*. (The same scoping is why a toolbar search field never sees the
    /// window's `onKeyPress` handlers.) Explicit properties work in either scope, which for a view
    /// used in two is the simpler contract anyway.
    let model: AppModel
    let backups: BackupRunner

    /// The filter bar's buttons are `.shelf(.secondary)`; the toolbar's is `.shelf(.primary)`.
    var isProminent: Bool = true

    var body: some View {
        Button {
            backups.backUpEveryProject()
        } label: {
            // "Back up N changed" once the facts are in, as the mockup draws it (DESIGN.md §3.1,
            // GitHub #59). Plain "Back up" until then, and when nothing has changed: the button
            // still works — a manual run is deliberately unfiltered — so offering "Back up 0
            // changed" would read as a disabled button that is not.
            Label(title, systemImage: "externaldrive.badge.timemachine")
        }
        .buttonStyle(.shelf(isProminent ? .primary : .secondary))
        .disabled(backups.isRunning || !backups.isReady || model.projects.isEmpty)
        .help(model.projects.isEmpty
            ? "There are no projects to back up yet"
            : "Copy every project to each destination set to take backups")
    }

    private var title: String {
        guard let changed = model.changedProjectCount, changed > 0 else { return "Back up" }
        return "Back up \(changed) changed"
    }
}
