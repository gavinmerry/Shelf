import SwiftUI

/// The project page (DESIGN.md §3.2). Shown in place of the library table while
/// `AppModel.openProjectID` is set; the project to render is `model.openedProject`.
struct ProjectTabContent: View {
    var body: some View {
        ProjectScreen()
    }
}
