import XCTest

/// Top-level navigation and the honesty of the screens behind it.
///
/// Backups & health and Archive are real screens since Phase 2. What is checked here is that an
/// untouched library shows them **empty and saying so** rather than populated with invented rows —
/// a backup timeline with plausible history for a project that has never been backed up would be
/// the worst thing either screen could do.
@MainActor
final class NavigationUITests: ShelfUITestCase {
    func testEverySectionButtonShowsItsOwnScreen() {
        waitForLaunch()

        XCTAssertTrue(app.buttons["Library"].isSelected, "Shelf should open on the Library")
        XCTAssertTrue(
            app.buttons["Add folder\(ellipsis)"].waitForExistence(timeout: 15),
            "An empty library should invite you to add a folder")

        app.buttons["Backups & health"].click()
        XCTAssertTrue(
            app.staticTexts["Backup destinations"].waitForExistence(timeout: 15),
            "Backups & health should show the destinations panel")
        XCTAssertTrue(app.buttons["Backups & health"].isSelected)

        app.buttons["Plugins"].click()
        XCTAssertTrue(
            waitForAny(pluginScreenStates, timeout: 30),
            "The Plugins section should show the plugins screen")
        XCTAssertTrue(app.buttons["Plugins"].isSelected)
        XCTAssertFalse(
            app.buttons["Add folder\(ellipsis)"].exists,
            "The Library screen should be gone, not just covered")

        app.buttons["Archive"].click()
        XCTAssertTrue(
            app.staticTexts["Ready to archive"].waitForExistence(timeout: 15),
            "Archive should show the ready-to-archive queue")
        XCTAssertTrue(app.buttons["Archive"].isSelected)

        app.buttons["Settings"].click()
        XCTAssertTrue(app.staticTexts["Library folders"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Settings"].isSelected)

        app.buttons["Library"].click()
        XCTAssertTrue(app.buttons["Add folder\(ellipsis)"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Library"].isSelected)
    }

    /// An untouched library must not be shown a history it does not have.
    func testBackupsAndArchiveSayTheyAreEmptyRatherThanInventingContent() {
        waitForLaunch()

        app.buttons["Backups & health"].click()
        XCTAssertTrue(app.staticTexts["Backup destinations"].waitForExistence(timeout: 15))
        XCTAssertTrue(
            text(containing: "No destination yet").exists,
            "With no destination the panel should say so, not show a card")
        XCTAssertTrue(
            text(containing: "Nothing has been copied anywhere yet.").exists,
            "The snapshot timeline must not invent rows for a project never backed up")

        app.buttons["Archive"].click()
        XCTAssertTrue(app.staticTexts["Ready to archive"].waitForExistence(timeout: 15))
        XCTAssertTrue(
            text(containing: "Nothing has been archived yet.").exists,
            "The archived list should say it is empty rather than showing nothing at all")
    }

    func testTheToolbarBackUpButtonIsPresentButSwitchedOff() throws {
        waitForLaunch()
        try skipIfWindowTooNarrowForTheFullLayout()

        let backUp = app.buttons["Back up"]
        XCTAssertTrue(backUp.waitForExistence(timeout: 15), "The toolbar should still show Back up")
        XCTAssertFalse(backUp.isEnabled, "Back up stays disabled until the toolbar is wired to the snapshot engine (#48)")
    }

    func testTheProjectPageBackUpAndArchiveButtonsArePresentButSwitchedOff() throws {
        let project = "Night Bus Home"
        try launchWithLibrary(projectNames: [project])
        try skipIfWindowTooNarrowForTheFullLayout()
        selectRow(project)
        XCTAssertTrue(detailPanel.waitForExistence(timeout: 10))
        detailPanel.buttons["Open project page \(ShelfGlyph.arrowRight)"].click()

        let backUpNow = app.buttons["Back up now"]
        let archive = app.buttons["Archive\(ellipsis)"]
        XCTAssertTrue(backUpNow.waitForExistence(timeout: 15), "The project page should show Back up now")
        XCTAssertTrue(archive.exists, "The project page should show Archive…")
        XCTAssertFalse(backUpNow.isEnabled, "Back up now stays disabled until the project page is wired to the engine (#48)")
        XCTAssertFalse(archive.isEnabled, "Archive… stays disabled until the project page hands off to the Archive screen (#48)")
        XCTAssertTrue(
            app.buttons["Show in Finder"].isEnabled,
            "The actions that do work should still be live, so disabled means disabled")
    }

    private var ellipsis: String { "\u{2026}" }

    /// Long copy cannot be matched by subscript (XCUITest caps string queries at 128 characters),
    /// so the load-bearing sentence is matched instead.
    private func text(containing fragment: String) -> XCUIElement {
        app.staticTexts
            .matching(NSPredicate(format: "value CONTAINS %@", fragment))
            .firstMatch
    }

    /// Every honest state the Plugins screen can be in: reading the folders on this Mac, nothing
    /// to show, or the real table with its subtitle.
    private var pluginScreenStates: [XCUIElement] {
        [
            app.staticTexts["Reading your plugin folders\(ellipsis)"].firstMatch,
            app.staticTexts["No plugins to show yet"].firstMatch,
            text(containing: "What\u{2019}s installed on this Mac, and which projects use what."),
        ]
    }
}
