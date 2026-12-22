import XCTest

/// The header search (DESIGN.md §3.1): it narrows the table, and clearing it gives the library
/// back.
@MainActor
final class LibrarySearchUITests: ShelfUITestCase {
    private let names = ["Night Bus Home", "Copper Ridge"]

    func testSearchingNarrowsTheTableAndClearingItRestoresTheLibrary() throws {
        try launchWithLibraryThenRequireToolbar(projectNames: names)
        XCTAssertEqual(projectTable.outlineRows.count, 2, "Both projects should be listed")

        let search = app.textFields["Search"]
        search.click()
        app.typeText("Copper")

        waitUntil("Searching should leave only Copper Ridge in the table") {
            self.row("Copper Ridge").exists && !self.row("Night Bus Home").exists
        }
        XCTAssertEqual(projectTable.outlineRows.count, 1)

        // The clear button reports itself as "Search" because `ShelfSearchField` labels the whole
        // field, so it has to be found by its symbol. That is worth fixing in the app.
        let clear = app.buttons["xmark.circle.fill"]
        XCTAssertTrue(clear.exists, "A search with text in it should offer a way to clear it")
        clear.click()

        waitUntil("Clearing the search should bring the whole library back") {
            self.row("Copper Ridge").exists && self.row("Night Bus Home").exists
        }
        XCTAssertEqual(projectTable.outlineRows.count, 2)
    }

    func testSearchingForSomethingNoProjectMatchesSaysSo() throws {
        try launchWithLibraryThenRequireToolbar(projectNames: names)

        let search = app.textFields["Search"]
        search.click()
        app.typeText("hydroponics")

        XCTAssertTrue(
            app.staticTexts["Nothing matches"].waitForExistence(timeout: 10),
            "An empty result should say nothing matches rather than showing a blank table")
        XCTAssertFalse(row("Copper Ridge").exists)
        XCTAssertFalse(row("Night Bus Home").exists)
    }
}
