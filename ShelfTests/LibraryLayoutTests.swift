import Foundation
import ShelfCore
import SwiftUI
import Testing
@testable import Shelf

/// What the Library needs to be wide enough for, and when it gives up (GitHub #2).
///
/// The point of deriving the breakpoint rather than picking one is that it cannot drift from the
/// columns it is derived from. These tests are what makes that true: add a column or widen one
/// without the breakpoint following, and `theBreakpointCoversEveryColumn` fails.
@MainActor
@Suite("Library layout")
struct LibraryLayoutTests {
    /// The sum, spelled out independently of the implementation's own arithmetic. If this is the
    /// only place the two agree, a change to either is caught here rather than on screen.
    @Test("The breakpoint covers every column, the sidebar and the panel")
    func theBreakpointCoversEveryColumn() {
        let columns = LibraryLayout.Column.play
            + LibraryLayout.Column.bounce
            + LibraryLayout.Column.projectMinimum
            + LibraryLayout.Column.status
            + LibraryLayout.Column.bpm
            + LibraryLayout.Column.key
            + LibraryLayout.Column.lengthMinimum
            + LibraryLayout.Column.samples
            + LibraryLayout.Column.backup

        #expect(LibraryLayout.tableMinimumWidth == columns)
        #expect(
            LibraryLayout.fullLayoutMinimumWidth
                == ShelfMetrics.Width.sidebar + columns + ShelfMetrics.Width.detailPanel
                    + ShelfMetrics.Spacing.hairline * 2)
    }

    /// The number itself, pinned. Not because 1644 is sacred, but because the issue estimated
    /// "roughly 1300pt" and the real figure being 344pt larger is the finding — the window Shelf
    /// opened at was never wide enough for its own layout. A change here should be deliberate.
    @Test("Needs 1644pt, which is more than the issue guessed")
    func needsMoreThanTheIssueGuessed() {
        #expect(LibraryLayout.tableMinimumWidth == 1_012)
        #expect(LibraryLayout.fullLayoutMinimumWidth == 1_644)
        #expect(LibraryLayout.fullLayoutMinimumWidth > 1_300, "The issue's estimate")
    }

    /// The window has to open wide enough for the layout, or the collapse is what everyone sees.
    @Test("The window opens wide enough for the full layout")
    func theWindowOpensWideEnough() {
        #expect(LibraryLayout.preferredWindowWidth >= LibraryLayout.fullLayoutMinimumWidth)
        #expect(
            !LibraryLayout.collapsesDetailPanel(contentWidth: LibraryLayout.preferredWindowWidth),
            "A window at the preferred width must not open collapsed")
        #expect(
            LibraryLayout.preferredWindowWidth > 1_320,
            "1320 was the old default, and it is below the breakpoint")
    }

    @Test(
        "Collapses below the breakpoint and not above it",
        arguments: [
            (1_643.0, true),
            (1_644.0, false),
            (1_645.0, false),
            (1_000.0, true),
            (1_320.0, true),
        ])
    func collapsesOnlyBelowTheBreakpoint(width: CGFloat, collapses: Bool) {
        #expect(LibraryLayout.collapsesDetailPanel(contentWidth: width) == collapses)
    }

    /// Zero is the first layout pass, before `GeometryReader` has measured anything. Treating it
    /// as narrow would collapse the panel for a frame on every launch, and move search into the
    /// filter bar and back out again — a visible flicker on a window that has plenty of room.
    @Test("An unmeasured width is not narrow")
    func doesNotCollapseBeforeMeasuring() {
        #expect(!LibraryLayout.collapsesDetailPanel(contentWidth: 0))
        #expect(!LibraryLayout.movesToolbarItemsToFilterBar(contentWidth: 0))
    }

    /// The toolbar's items and the panel move together. They are different failures, but at the
    /// same width — stated as a test so a future second breakpoint has to be a deliberate change.
    @Test(
        "Toolbar items move at the same width the panel collapses at",
        arguments: [900.0, 1_500.0, 1_700.0, 2_400.0])
    func toolbarItemsMoveWithThePanel(width: CGFloat) {
        #expect(
            LibraryLayout.movesToolbarItemsToFilterBar(contentWidth: width)
                == LibraryLayout.collapsesDetailPanel(contentWidth: width))
    }

    // MARK: - The model's side

    private func makeModel() throws -> AppModel {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return AppModel.preview(
            database: try ShelfDatabase(fileURL: folder.appendingPathComponent("library.db")))
    }

    @Test("The model reports narrow from the measured width")
    func theModelFollowsTheMeasuredWidth() throws {
        let model = try makeModel()
        #expect(!model.libraryIsNarrow, "Nothing measured yet")

        model.setLibraryContentWidth(1_200)
        #expect(model.libraryIsNarrow)

        model.setLibraryContentWidth(1_800)
        #expect(!model.libraryIsNarrow)
    }

    /// Sub-point changes are ignored: `GeometryReader` reports fractional widths during a live
    /// resize, and writing an `@Observable` property on every one of them redraws the whole screen
    /// for a change nobody can see.
    @Test("Ignores a width that has not really changed")
    func ignoresNoiseFromALiveResize() throws {
        let model = try makeModel()
        model.setLibraryContentWidth(1_800)

        model.setLibraryContentWidth(1_800.2)

        #expect(model.libraryContentWidth == 1_800)
    }

    /// The reveal toggle must not become a hidden mode. Widening the window puts the panel back,
    /// so the next narrow window starts from the default again rather than from whatever was set
    /// an hour ago.
    @Test("Widening the window clears the reveal")
    func wideningClearsTheReveal() throws {
        let model = try makeModel()
        model.setLibraryContentWidth(1_200)
        model.showsDetailPanelWhenNarrow = true

        // `LibraryScreen` does the clearing, on `onChange(of: model.libraryIsNarrow)`. What is
        // asserted here is the state it acts on, since the view cannot be driven from a unit test.
        model.setLibraryContentWidth(1_800)

        #expect(!model.libraryIsNarrow, "Which is what the screen reacts to by clearing the reveal")
    }
}
