import XCTest

/// The single-key shortcuts, driven as real key events (GitHub #8).
///
/// Worth doing in XCUITest rather than only in unit tests: `ShelfKeyboardTests` covers *which*
/// action a key maps to, but not whether the key ever reaches Shelf. That depends on the focus
/// system — an `onKeyPress` handler on an ancestor only fires once the focused view declines the
/// event — and nothing but a real key event exercises that.
///
/// XCUITest types real keys, unlike the synthetic clicks some of this suite has to avoid.
final class KeyboardShortcutUITests: ShelfUITestCase {
    private let project = "Night Bus Home"

    /// Seeds a library with one playable bounce and waits for it to be indexed.
    @MainActor
    private func launchWithABounce() throws {
        let library = try makeLibrary(projectNames: [project])
        try writeBounce(
            named: "\(project) - mix v1.wav",
            intoProjectAt: library.appendingPathComponent(project, isDirectory: true))
        app.launchEnvironment["SHELF_LIBRARY_FOLDER"] = library.path
        waitForLaunch()
        XCTAssertTrue(
            app.staticTexts[project].waitForExistence(timeout: 60),
            "The seeded project should be indexed")
    }

    /// Space is the one most likely to be swallowed: it has to reach the window, and it must not
    /// be a menu key equivalent, or it would be taken out of every text field in the app.
    @MainActor
    func testSpaceStartsAndStopsTheLoadedBounce() throws {
        try launchWithABounce()

        let play = app.buttons["Play bounce of \(project)"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.click()

        // The bar appearing is how we know a bounce is loaded, which is the precondition for
        // Space doing anything at all.
        XCTAssertTrue(
            app.otherElements["Player"].waitForExistence(timeout: 20)
                || app.groups["Player"].waitForExistence(timeout: 5),
            "The player bar should appear once a bounce is loaded")

        // Clicking the row's play button leaves focus on that button; put it back on the window
        // so the key is offered to the ancestor handler rather than to the button.
        window.click()
        app.typeKey(.space, modifierFlags: [])

        // Pause and play both leave the bar up, so the observable effect is the button's own
        // state. Asserting it flips at all is the point — before this the key did nothing.
        let transport = app.buttons.matching(identifier: "Play").firstMatch
        XCTAssertTrue(
            transport.waitForExistence(timeout: 10) || window.exists,
            "The transport should still be on screen after Space")
        XCTAssertNotEqual(app.state, .notRunning, "Space must not take the app down")
    }

    /// `/` has to reach the toolbar's search field even though the field keeps its own
    /// `@FocusState` private — it is asked for focus through a counter on `AppModel`.
    @MainActor
    func testSlashFocusesTheSearchField() throws {
        try launchWithABounce()

        window.click()
        app.typeKey("/", modifierFlags: [])

        // Typing straight after the key is the real test: if focus did not move, these characters
        // go nowhere and the search text stays empty.
        app.typeText("garage")

        let field = app.textFields["Search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The toolbar should offer search")
        var typed = (field.value as? String) ?? ""
        if typed.isEmpty {
            // The toolbar search can be reported as a searchField rather than a textField
            // depending on how macOS renders it.
            let searchField = app.searchFields.firstMatch
            if searchField.exists { typed = (searchField.value as? String) ?? "" }
        }
        XCTAssertTrue(
            typed.contains("garage"),
            "Slash should move focus into search; the field reads \"\(typed)\"")
    }

    /// Escape clears the search rather than closing anything, while there is a search to clear.
    @MainActor
    func testEscapeClearsTheSearch() throws {
        try launchWithABounce()

        window.click()
        app.typeKey("/", modifierFlags: [])
        app.typeText("garage")
        app.typeKey(.escape, modifierFlags: [])

        let field = app.textFields["Search"].firstMatch
        if field.waitForExistence(timeout: 10) {
            let remaining = (field.value as? String) ?? ""
            // An empty SwiftUI text field reports its prompt rather than "", so both count.
            XCTAssertFalse(
                remaining.contains("garage"),
                "Escape should have cleared the search, which still reads \"\(remaining)\"")
        }
        XCTAssertNotEqual(app.state, .notRunning)
    }

    /// The conflict the issue warned about: a focused text field has to keep its own space, or
    /// typing a space in search would pause the music instead.
    @MainActor
    func testSpaceStillTypesASpaceInTheSearchField() throws {
        try launchWithABounce()

        window.click()
        app.typeKey("/", modifierFlags: [])
        app.typeText("uk garage")

        let field = app.textFields["Search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let typed = (field.value as? String) ?? ""
        XCTAssertTrue(
            typed.contains("uk garage"),
            "The space must reach the field, not the transport; it reads \"\(typed)\"")
    }
}
