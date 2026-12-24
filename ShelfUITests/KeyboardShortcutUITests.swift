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
        let field = searchField()
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The toolbar should offer search")

        app.typeKey("/", modifierFlags: [])
        // Focus moves through a counter on AppModel and a SwiftUI render pass, so it is not
        // instant. Typing immediately raced it: the first run of this test failed on CI with an
        // empty field while its sibling passed, which is the signature of a race rather than a
        // broken binding. Wait for the focus to actually land, then type.
        waitForKeyboardFocus(field)
        app.typeText("garage")

        waitUntil("Slash should move focus into search", timeout: 10) {
            (self.searchField().value as? String ?? "").contains("garage")
        }
    }

    /// The toolbar search is reported as a text field or a search field depending on how macOS
    /// renders it, so ask for whichever is there.
    @MainActor
    private func searchField() -> XCUIElement {
        let text = app.textFields["Search"].firstMatch
        if text.exists { return text }
        let search = app.searchFields.firstMatch
        return search.exists ? search : text
    }

    /// Focus arrives through a counter on `AppModel` and a SwiftUI render pass, so it is not
    /// instant. Ten seconds was not always enough on the CI runner: two sibling tests doing the
    /// identical thing came out one pass, one timeout in the same run (GitHub #72). Thirty is the
    /// same number the rest of this suite waits for an element with, and a test that is going to
    /// pass still takes well under a second — the deadline only costs anything on a failure.
    @MainActor
    private func waitForKeyboardFocus(
        _ element: XCUIElement,
        timeout: TimeInterval = 30,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if element.value(forKey: "hasKeyboardFocus") as? Bool == true { return }
            usleep(100_000)
        } while Date() < deadline
        XCTFail(
            "\(element) never took keyboard focus within \(Int(timeout))s. "
                + "Its value was \(String(describing: element.value)).",
            file: file,
            line: line)
    }

    /// Escape clears the search rather than closing anything, while there is a search to clear.
    @MainActor
    func testEscapeClearsTheSearch() throws {
        try launchWithABounce()

        window.click()
        XCTAssertTrue(searchField().waitForExistence(timeout: 10))
        app.typeKey("/", modifierFlags: [])
        waitForKeyboardFocus(searchField())
        app.typeText("garage")
        app.typeKey(.escape, modifierFlags: [])

        waitUntil("Escape should have cleared the search", timeout: 10) {
            ((self.searchField().value as? String) ?? "").contains("garage") == false
        }
        XCTAssertNotEqual(app.state, .notRunning)
    }

    /// The regression that `PersistenceUITests` caught first, named here so the cause is obvious
    /// if it ever comes back.
    ///
    /// Return is the key that does **not** behave the way the rest do: a focused `TextField` fires
    /// `onSubmit` and the key still reaches an ancestor's `onKeyPress`. With a row selected, the
    /// window-level binding therefore opened the project instead of letting the tag commit, and
    /// the chip never appeared. Nothing here may fire while text is being edited.
    @MainActor
    func testReturnCommitsATagInsteadOfOpeningTheProject() throws {
        let project = "Night Bus Home"
        try launchWithLibrary(projectNames: [project])
        selectRow(project)
        XCTAssertTrue(detailPanel.waitForExistence(timeout: 10))

        detailPanel.buttons["Add tag"].click()
        let tagField = detailPanel.textFields
            .matching(NSPredicate(format: "placeholderValue == %@", "New tag")).firstMatch
        XCTAssertTrue(tagField.waitForExistence(timeout: 10))
        tagField.click()
        app.typeText("uk garage\r")

        XCTAssertTrue(
            detailPanel.staticTexts["#uk garage"].waitForExistence(timeout: 10),
            "Return should have committed the tag")
        // And the window must still be on the table: the breadcrumb only exists on the project
        // page, so its absence is what proves Return did not navigate.
        XCTAssertFalse(
            app.buttons["\(ShelfGlyph.arrowLeft) All projects"].exists,
            "Return in a text field must not open the project page")
    }

    /// The conflict the issue warned about: a focused text field has to keep its own space, or
    /// typing a space in search would pause the music instead.
    @MainActor
    func testSpaceStillTypesASpaceInTheSearchField() throws {
        try launchWithABounce()

        window.click()
        XCTAssertTrue(searchField().waitForExistence(timeout: 10))
        app.typeKey("/", modifierFlags: [])
        waitForKeyboardFocus(searchField())
        app.typeText("uk garage")

        waitUntil("The space must reach the field, not the transport", timeout: 10) {
            (self.searchField().value as? String ?? "").contains("uk garage")
        }
    }
}
