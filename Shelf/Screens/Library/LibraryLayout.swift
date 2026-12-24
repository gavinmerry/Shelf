import SwiftUI

/// How wide the Library needs to be, and what to drop when it is not (DESIGN.md §3.1, GitHub #2).
///
/// The screen is a fixed sidebar, a flexible table and a fixed detail panel. Below a certain width
/// the table is squeezed past the point where its own columns fit, and macOS starts folding the
/// toolbar into an overflow menu — so the layout used to be *clipped* rather than collapsing: the
/// panel was cut off and search disappeared into a `»` menu. Four XCUITests that pass on a laptop
/// failed on a GitHub runner, whose screen is narrower, and now skip instead.
///
/// **The breakpoint is derived, not chosen.** Every number below comes from the same constants the
/// views lay themselves out with, so the width the layout collapses at cannot drift away from the
/// width it actually needs — which is what a hand-picked number would do the first time a column
/// was added or widened.
///
/// It also comes out **larger than the issue's estimate of "roughly 1300pt": 1644.** The nine fixed
/// columns alone need 1012 before the sidebar's 230 and the panel's 400 are counted. That is the
/// real answer and it is worth stating rather than tuning away, because it means the window Shelf
/// opened at — 1320 — was never wide enough for its own designed layout, which is why the panel
/// looked clipped rather than merely tight. `RootView` now opens wider.
@MainActor
enum LibraryLayout {
    /// The table's columns, at the widths `LibraryTable` declares. Summed rather than listed twice:
    /// this *is* the declaration, and the table reads it.
    @MainActor
    enum Column {
        static let play: CGFloat = 44
        static let bounce = LibraryWaveformThumbnail.size.width + ShelfMetrics.Spacing.m
        /// The only flexible one. `minimum` is what the breakpoint is computed against; `ideal` is
        /// what it opens at when there is room.
        static let projectMinimum: CGFloat = 180
        static let projectIdeal: CGFloat = 280
        static let status: CGFloat = 110
        static let bpm: CGFloat = 70
        static let key: CGFloat = 80
        static let lengthMinimum: CGFloat = 150
        static let lengthIdeal: CGFloat = 180
        static let samples: CGFloat = 130
        static let backup: CGFloat = 120
    }

    /// The narrowest the table can be drawn without a column being cut off. 1012pt today.
    ///
    /// Split in two for the compiler's sake, not for the reader's: as one nine-term sum of mixed
    /// literals and computed constants it exceeds Swift's type-check budget.
    static let tableMinimumWidth: CGFloat = fixedColumnsWidth + Column.projectMinimum

    private static let fixedColumnsWidth: CGFloat = {
        let fixed: [CGFloat] = [
            Column.play, Column.bounce, Column.status, Column.bpm,
            Column.key, Column.lengthMinimum, Column.samples, Column.backup,
        ]
        return fixed.reduce(0, +)
    }()

    /// The narrowest the sidebar, table and detail panel all fit side by side, dividers included.
    /// 1644pt today.
    static let fullLayoutMinimumWidth: CGFloat = {
        let dividers = ShelfMetrics.Spacing.hairline * 2
        return ShelfMetrics.Width.sidebar + tableMinimumWidth
            + ShelfMetrics.Width.detailPanel + dividers
    }()

    /// What `RootView` should open at: the full layout, with a little room for the table to
    /// breathe past its minimum. macOS shrinks a default size to fit the screen, so on a laptop
    /// narrower than this the window simply opens collapsed — which is the whole point.
    static let preferredWindowWidth: CGFloat = fullLayoutMinimumWidth + 60

    /// Whether the detail panel has to come off the screen at this width.
    ///
    /// `width` is the Library's own content width, not the window's: the window is wider than its
    /// content by whatever the chrome takes, and measuring the wrong one is how the breakpoint
    /// ended up above the default window size.
    static func collapsesDetailPanel(contentWidth width: CGFloat) -> Bool {
        // A width of zero is the first layout pass, before anything has been measured. Treating it
        // as narrow would flash the collapsed layout on every launch.
        guard width > 0 else { return false }
        return width < fullLayoutMinimumWidth
    }

    /// Whether the toolbar's Library-specific items have to move into the filter bar — search, the
    /// scan status and **Back up** (GitHub #2, #78).
    ///
    /// The same breakpoint as the panel, deliberately. They are different failures — the panel runs
    /// out of room between the sidebar and the table's columns, while macOS folds toolbar items
    /// into a `»` menu based on what the whole toolbar carries — but the Library fills the window,
    /// so the two widths are within a few points of each other, and inventing a second constant to
    /// express that would be a number with nothing behind it. One breakpoint: below it the layout
    /// is the narrow one, and the things that would vanish into `»` live in the filter bar instead,
    /// where they are always reachable.
    static func movesToolbarItemsToFilterBar(contentWidth width: CGFloat) -> Bool {
        collapsesDetailPanel(contentWidth: width)
    }
}
