import XCTest

/// Getting from a table row to the project itself, without going through the detail panel.
///
/// Double-click to open is the macOS convention for a list of things, and right-click is where the
/// per-row actions live. `LibraryTable.menu(for:)` built the right four actions long before
/// anything attached them, so these tests exercise the wiring rather than the menu's contents.
@MainActor
final class LibraryRowActionsUITests: ShelfUITestCase {
    private let project = "Night Bus Home"

    func testDoubleClickingARowOpensItsProjectPage() throws {
        try launchWithLibrary(projectNames: [project])
        selectRow(project)

        row(project).doubleClick()

        XCTAssertTrue(
            app.buttons[allProjectsBreadcrumb].waitForExistence(timeout: 15),
            "Double-clicking a row should open that project's page")
        XCTAssertTrue(
            app.staticTexts[project].exists,
            "The page that opened should be for the project that was double-clicked")
    }

    func testTheRowContextMenuOffersTheProjectActions() throws {
        try launchWithLibrary(projectNames: [project])
        selectRow(project)

        row(project).rightClick()

        let openPage = app.menuItems["Open project page"]
        XCTAssertTrue(
            openPage.waitForExistence(timeout: 10),
            "Right-clicking a row should offer its actions")
        XCTAssertTrue(app.menuItems["Open in Live"].exists, "The menu should offer Open in Live")
        XCTAssertTrue(app.menuItems["Show in Finder"].exists, "The menu should offer Show in Finder")
        XCTAssertTrue(app.menuItems["Copy path"].exists, "The menu should offer Copy path")

        // Only this one is safe to actually press: the other three hand the project to Finder,
        // Live or the pasteboard, which is not this test's business.
        openPage.click()
        XCTAssertTrue(
            app.buttons[allProjectsBreadcrumb].waitForExistence(timeout: 15),
            "Open project page should open the project page")
    }

    /// The play button in the first column keeps its own clicks. Double-clicking it has to play
    /// the bounce and *not* also open the project, or the quickest way to audition a project
    /// would navigate away from the list.
    func testDoubleClickingThePlayButtonPlaysWithoutOpeningTheProjectPage() throws {
        let library = try makeLibrary(projectNames: [project])
        try writeBounce(
            named: "\(project) - mix v1.wav",
            intoProjectAt: library.appendingPathComponent(project, isDirectory: true))

        app.launchEnvironment["SHELF_LIBRARY_FOLDER"] = library.path
        waitForLaunch()
        XCTAssertTrue(
            app.staticTexts[project].waitForExistence(timeout: 90),
            "The seeded project should be indexed")

        let play = app.buttons["Play bounce of \(project)"]
        XCTAssertTrue(play.waitForExistence(timeout: 20), "The row should offer a play button")
        waitUntil("A project with a bounce should have play enabled", timeout: 60) {
            play.isEnabled
        }
        play.doubleClick()

        XCTAssertTrue(
            app.otherElements["Player"].waitForExistence(timeout: 20)
                || app.groups["Player"].waitForExistence(timeout: 5),
            "Pressing play should load the bounce")
        XCTAssertFalse(
            app.buttons[allProjectsBreadcrumb].exists,
            "A double-click on the play button must not also open the project page")
        XCTAssertTrue(
            projectTable.exists,
            "The library table should still be the thing on screen")
    }

    private var allProjectsBreadcrumb: String { "\(ShelfGlyph.arrowLeft) All projects" }
}
