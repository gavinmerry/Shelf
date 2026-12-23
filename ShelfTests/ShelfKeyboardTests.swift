import Foundation
import ShelfCore
import SwiftUI
import Testing
@testable import Shelf

/// Which single key does what, and — more importantly — which keys Shelf declines (GitHub #8).
///
/// Declining is the interesting half. These are all bare keys, which is also what a text field
/// wants, so the rule is that Shelf only claims one when claiming it cannot take the key away from
/// something that needs it more. `nil` here means "report `.ignored`", which is what lets the key
/// carry on to whatever else might want it.
///
/// The focus-level conflicts — a focused `StarRating` keeping the arrows, a focused `TextField`
/// keeping Space — are not decided here at all. They are handled by `onKeyPress` only reaching an
/// ancestor once the focused view returns `.ignored`, so there is nothing in this table about them
/// and nothing here that could get them wrong.
@Suite("Single-key shortcuts")
struct ShelfKeyboardTests {
    private let playing = ShelfKeyContext(hasLoadedBounce: true)
    private let nothingLoaded = ShelfKeyContext(hasLoadedBounce: false)

    /// A model with a throwaway database behind it. Only the navigation state is exercised, so
    /// nothing is ever scanned — `RecordingIndexer` is here to satisfy the initialiser.
    @MainActor
    private func makeModel() throws -> AppModel {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("keyboard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = try ShelfDatabase(fileURL: folder.appendingPathComponent("library.db"))
        return AppModel(database: database, indexer: RecordingIndexer())
    }

    // MARK: - Space

    @Test("Space plays and pauses once a bounce is loaded")
    func spaceTogglesPlayback() {
        #expect(ShelfKeyboard.action(for: .space, in: playing) == .togglePlayPause)
    }

    /// There is no "start the first bounce" behaviour, because which one that would be is
    /// ambiguous — so with nothing loaded the key is left alone rather than swallowed into a no-op.
    @Test("Space is left alone when there is nothing to play")
    func spaceIsIgnoredWithNothingLoaded() {
        #expect(ShelfKeyboard.action(for: .space, in: nothingLoaded) == nil)
    }

    // MARK: - Slash

    @Test("Slash asks for the search field, whatever else is going on")
    func slashFocusesSearch() {
        #expect(ShelfKeyboard.action(for: "/", in: nothingLoaded) == .focusSearch)
        #expect(ShelfKeyboard.action(for: "/", in: playing) == .focusSearch)

        var onProjectPage = playing
        onProjectPage.isShowingProjectPage = true
        #expect(
            ShelfKeyboard.action(for: "/", in: onProjectPage) == .focusSearch,
            "The search field is in the window toolbar, so it is reachable from the project page too")
    }

    // MARK: - Escape

    @Test("Escape clears a search that has something in it")
    func escapeClearsTheSearch() {
        var searching = nothingLoaded
        searching.searchText = "garage"
        #expect(ShelfKeyboard.action(for: .escape, in: searching) == .clearSearch)
    }

    @Test("Escape closes the project page when there is no search to clear")
    func escapeClosesTheProjectPage() {
        var open = nothingLoaded
        open.isShowingProjectPage = true
        #expect(ShelfKeyboard.action(for: .escape, in: open) == .closeProject)
    }

    /// The project page has no search box on screen, so clearing one there would change something
    /// the user cannot see while appearing to do nothing.
    @Test("On the project page Escape closes the page even with a search set")
    func escapeOnTheProjectPageClosesRatherThanClears() {
        var open = nothingLoaded
        open.isShowingProjectPage = true
        open.searchText = "garage"
        #expect(ShelfKeyboard.action(for: .escape, in: open) == .closeProject)
    }

    @Test("Escape does nothing when there is nothing to undo")
    func escapeIsIgnoredWhenThereIsNothingToClose() {
        #expect(ShelfKeyboard.action(for: .escape, in: nothingLoaded) == nil)
    }

    // MARK: - Arrows

    @Test("The arrows seek by the same step the skip buttons use")
    func arrowsSeek() {
        #expect(
            ShelfKeyboard.action(for: .leftArrow, in: playing)
                == .seek(by: -ShelfKeyboard.seekSeconds))
        #expect(
            ShelfKeyboard.action(for: .rightArrow, in: playing)
                == .seek(by: ShelfKeyboard.seekSeconds))
        #expect(
            ShelfKeyboard.seekSeconds == BouncePlayerPanel.skipSeconds,
            "Keyboard and buttons must move by the same amount, or it reads as a bug")
    }

    /// With nothing loaded the arrows have to stay available — the Library table and `StarRating`
    /// both use them, and stealing them for a transport that is not playing anything would break
    /// navigation to no purpose.
    @Test("The arrows are left alone when nothing is loaded")
    func arrowsAreIgnoredWithNothingLoaded() {
        #expect(ShelfKeyboard.action(for: .leftArrow, in: nothingLoaded) == nil)
        #expect(ShelfKeyboard.action(for: .rightArrow, in: nothingLoaded) == nil)
    }

    // MARK: - Return

    @Test("Return opens the selected row")
    func returnOpensTheSelectedProject() {
        var selected = nothingLoaded
        selected.selectedProjectID = 7
        #expect(ShelfKeyboard.action(for: .return, in: selected) == .openSelectedProject(id: 7))
    }

    @Test("Return does nothing with no row selected")
    func returnNeedsASelection() {
        #expect(ShelfKeyboard.action(for: .return, in: nothingLoaded) == nil)
    }

    /// Re-opening the project already open would do nothing visible, and Return on that page
    /// belongs to whatever is focused there.
    @Test("Return is left alone on the project page")
    func returnIsIgnoredOnTheProjectPage() {
        var open = nothingLoaded
        open.selectedProjectID = 7
        open.isShowingProjectPage = true
        #expect(ShelfKeyboard.action(for: .return, in: open) == nil)
    }

    // MARK: - Everything else

    @Test("Keys Shelf has no binding for are left alone")
    func unboundKeysAreIgnored() {
        let everything = ShelfKeyContext(
            hasLoadedBounce: true,
            searchText: "garage",
            isShowingProjectPage: true,
            selectedProjectID: 7)
        for key: KeyEquivalent in ["a", "z", "1", .upArrow, .downArrow, .tab, .delete] {
            #expect(
                ShelfKeyboard.action(for: key, in: everything) == nil,
                "\(key.character) should not be claimed")
        }
    }

    /// ↑ and ↓ in particular: the Library table needs them, and `LibraryTable.swift` records how
    /// much trouble its focus handling was to get right.
    @Test("Up and down are never claimed, because the table needs them")
    func verticalArrowsBelongToTheTable() {
        #expect(ShelfKeyboard.action(for: .upArrow, in: playing) == nil)
        #expect(ShelfKeyboard.action(for: .downArrow, in: playing) == nil)
    }

    // MARK: - Asking for the search field

    @MainActor
    @Test("Asking for search bumps a counter, so repeat presses are separate requests")
    func focusSearchIsRepeatable() throws {
        let model = try makeModel()
        #expect(model.searchFocusRequests == 0, "Launching must not steal focus into the search box")

        model.focusSearch()
        #expect(model.searchFocusRequests == 1)
        model.focusSearch()
        #expect(model.searchFocusRequests == 2, "A second press is a second request, not a no-op")
    }

    @MainActor
    @Test("Asking for search leaves the project page and returns to the Library")
    func focusSearchComesBackToTheLibrary() throws {
        let model = try makeModel()
        model.show(.settings)
        model.openProject(id: 7)

        model.focusSearch()

        #expect(model.selectedTab == .library, "Searching from Settings should show the results")
        #expect(model.openProjectID == nil)
    }
}
