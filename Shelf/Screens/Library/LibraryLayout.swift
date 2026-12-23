import SwiftUI

/// How much of the Library fits at a given window width (DESIGN.md §3.1).
///
/// The full layout is a 230pt sidebar, the table, and a 400pt detail panel. The panel and the
/// sidebar are fixed, so every point the window loses comes out of the table: at 1000pt — the
/// narrowest the window can be dragged — the table was down to 372pt against a 1012pt minimum,
/// which cut off everything from LENGTH rightwards. Nothing told the user that; the columns were
/// simply not there.
///
/// So below the breakpoint the panel stops being part of the row. The table gets the width back,
/// and the panel returns on request, floating over the table rather than squeezing it again.
struct LibraryLayout: Equatable {
    /// The sidebar, a table with room for its columns, and the panel. Measured rather than
    /// chosen: it is where the window stops being able to show all three at once.
    static let breakpoint: CGFloat =
        ShelfMetrics.Width.sidebar + 670 + ShelfMetrics.Width.detailPanel

    /// The width of the window the Library is laid out in. Zero before the first measurement,
    /// which counts as wide: a window that has not been measured yet is far more likely to be
    /// the 1320pt default than a narrow one, and guessing narrow would flash the panel away.
    var width: CGFloat

    /// Whether the user has asked for the panel. Only consulted when the window is narrow;
    /// a wide window always shows it.
    var isPanelRevealed: Bool

    var isNarrow: Bool { width > 0 && width < Self.breakpoint }

    /// The panel sits in the row and takes its 400pt out of the table.
    var showsPanelBesideTheTable: Bool { !isNarrow }

    /// The panel floats over the trailing edge of the table, which keeps its own width.
    var showsPanelOverTheTable: Bool { isNarrow && isPanelRevealed }

    /// Only worth offering when the panel is not already on screen for free.
    var showsDetailsToggle: Bool { isNarrow }
}

// MARK: - The measured window width

private struct ShelfWindowWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// The window's content width, measured once by `RootView` and read by the screens that
    /// have to change shape. Zero means "not measured yet".
    var shelfWindowWidth: CGFloat {
        get { self[ShelfWindowWidthKey.self] }
        set { self[ShelfWindowWidthKey.self] = newValue }
    }
}
