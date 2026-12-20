import SwiftUI

/// The Library tab. `RootView` has already resolved first-run and the project-page route,
/// so this can assume at least one library folder exists.
struct LibraryTabContent: View {
    var body: some View {
        LibraryScreen()
    }
}
