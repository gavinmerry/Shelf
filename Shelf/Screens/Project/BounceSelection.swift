import Foundation

/// Which bounce the project page has selected, remembered against the project it belongs to.
///
/// The selection has to survive a redraw — `ProjectDetail` is reloaded off the main actor every
/// time the page appears, and a selection recomputed from the items each pass would snap back to
/// the newest bounce while you were listening to an older one.
///
/// Storing a bare `URL?` does survive the redraw, but it also survives opening a *different*
/// project: the new page would show the previous project's bounce as selected until
/// `BouncePlayerPanel`'s `onChange(of: items)` fallback caught up, one frame later. Pairing the
/// URL with the project it was made for makes that reset exact — a read for another project is
/// nil immediately, with no frame in between — and keeps it testable without a view.
struct BounceSelection: Equatable {
    private var projectID: Int64?
    private var url: URL?

    /// Nil when nothing is selected, or when the remembered selection belongs to another project.
    func selection(for projectID: Int64) -> URL? {
        self.projectID == projectID ? url : nil
    }

    mutating func select(_ url: URL?, for projectID: Int64) {
        self.projectID = projectID
        self.url = url
    }
}
