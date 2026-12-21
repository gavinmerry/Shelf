import XCTest

/// The one thing in Shelf a rescan cannot rebuild: notes, tags, ratings, statuses and to-dos
/// (DESIGN.md §3.2, §9). Every test here relaunches the app against the same database and then
/// reads the value back out of the interface.
@MainActor
final class PersistenceUITests: ShelfUITestCase {
    private let project = "Night Bus Home"
    private let note = "kick too boomy at the drop"
    private let tag = "uk garage"

    func testANoteATagAndAStatusSurviveARelaunch() throws {
        try launchWithLibrary(projectNames: [project])
        selectRow(project)
        XCTAssertTrue(detailPanel.waitForExistence(timeout: 10))

        let notes = detailPanel.textViews.firstMatch
        notes.click()
        app.typeText(note)
        waitUntil("The note should be in the panel before relaunching") {
            notes.value as? String == self.note
        }

        detailPanel.buttons["Add tag"].click()
        let tagField = detailPanel.textFields
            .matching(NSPredicate(format: "placeholderValue == %@", "New tag")).firstMatch
        XCTAssertTrue(tagField.waitForExistence(timeout: 10), "The new-tag field should appear")
        tagField.click()
        app.typeText("\(tag)\r")
        XCTAssertTrue(
            detailPanel.staticTexts["#\(tag)"].waitForExistence(timeout: 10),
            "The tag should appear as a chip in the panel")

        detailPanel.buttons["Open project page \(ShelfGlyph.arrowRight)"].click()
        app.menuButtons["Status: Idea"].click()
        app.menuItems["Mixing"].click()
        XCTAssertTrue(
            app.menuButtons["Status: Mixing"].waitForExistence(timeout: 10),
            "The project page should show the new status")
        app.buttons["\(ShelfGlyph.arrowLeft) All projects"].click()
        XCTAssertTrue(
            projectTable.staticTexts["Status: Mixing"].waitForExistence(timeout: 10),
            "The table should show the new status")

        relaunch()
        XCTAssertTrue(row(project).waitForExistence(timeout: 60))
        selectRow(project)
        XCTAssertTrue(detailPanel.waitForExistence(timeout: 10))

        XCTAssertEqual(
            detailPanel.textViews.firstMatch.value as? String, note,
            "The note did not survive the relaunch")
        XCTAssertTrue(
            detailPanel.staticTexts["#\(tag)"].exists,
            "The tag did not survive the relaunch")
        XCTAssertTrue(
            projectTable.staticTexts["Status: Mixing"].exists,
            "The status did not survive the relaunch")
        XCTAssertTrue(
            detailPanel.staticTexts["Status: Mixing"].exists,
            "The panel should agree with the table about the status")
    }

    func testToDosSurviveARelaunchInTheOrderTheyWereAdded() throws {
        try launchWithLibrary(projectNames: [project])
        selectRow(project)
        XCTAssertTrue(detailPanel.waitForExistence(timeout: 10))
        detailPanel.buttons["Open project page \(ShelfGlyph.arrowRight)"].click()

        let field = app.textFields
            .matching(NSPredicate(format: "placeholderValue == %@", "Add a to-do")).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 15), "The to-do field should be on the page")
        field.click()
        app.typeText("bounce a reference\r")
        XCTAssertTrue(app.staticTexts["bounce a reference"].waitForExistence(timeout: 10))
        app.typeText("retune the bass\r")
        XCTAssertTrue(app.staticTexts["retune the bass"].waitForExistence(timeout: 10))
        XCTAssertLessThan(
            app.staticTexts["bounce a reference"].frame.minY,
            app.staticTexts["retune the bass"].frame.minY,
            "The first to-do added should sit above the second")

        relaunch()
        XCTAssertTrue(row(project).waitForExistence(timeout: 60))
        selectRow(project)
        detailPanel.buttons["Open project page \(ShelfGlyph.arrowRight)"].click()

        let first = app.staticTexts["bounce a reference"]
        let second = app.staticTexts["retune the bass"]
        XCTAssertTrue(first.waitForExistence(timeout: 20), "The first to-do did not survive")
        XCTAssertTrue(second.waitForExistence(timeout: 10), "The second to-do did not survive")
        XCTAssertLessThan(
            first.frame.minY, second.frame.minY,
            "The to-dos came back in a different order")
        XCTAssertTrue(
            app.checkBoxes["bounce a reference"].exists,
            "A restored to-do should still have its tick box")
    }

    /// The star control is a single accessibility element that reports no value — `StarRating`
    /// combines its children and SwiftUI does not surface its `accessibilityValue` — so a rating
    /// cannot be read back through the interface by a test or by VoiceOver. The click is a real
    /// one at the fifth star; the readback is from Shelf's own throwaway database, which is the
    /// only place the number is visible. Assert through the UI once the control exposes a value.
    func testARatingSurvivesARelaunch() throws {
        try launchWithLibrary(projectNames: [project])
        selectRow(project)
        XCTAssertTrue(detailPanel.waitForExistence(timeout: 10))

        let stars = detailPanel.descendants(matching: .any)
            .matching(identifier: "Rating").firstMatch
        XCTAssertTrue(stars.waitForExistence(timeout: 10), "The panel should offer a star rating")
        // Retry rather than click once: on a loaded machine the panel can still be settling, and
        // a hit on the fifth star is a small target. The condition is the stored rating itself.
        let deadline = Date().addingTimeInterval(30)
        repeat {
            stars.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).click()
            if storedRatings()[project] == 5 { break }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline

        XCTAssertEqual(
            storedRatings()[project], 5,
            "Clicking the fifth star should rate the project 5")

        relaunch()
        XCTAssertTrue(row(project).waitForExistence(timeout: 60))

        XCTAssertEqual(
            storedRatings()[project], 5,
            "The rating did not survive the relaunch")
    }

    func testASettingsToggleSurvivesARelaunch() {
        waitForLaunch()
        app.buttons["Settings"].click()

        let watchFolders = app.switches.element(boundBy: 0)
        XCTAssertTrue(watchFolders.waitForExistence(timeout: 15), "Settings should show its toggles")
        // The switch is in the tree a moment before its state is, so wait for the state itself.
        waitUntil("Watching folders is on by default") {
            self.isOn(watchFolders) == true
        }

        watchFolders.click()

        waitUntil("Switching watching off should say so in the caption") {
            self.app.staticTexts
                .matching(NSPredicate(format: "value CONTAINS %@", "Rescan by hand"))
                .firstMatch.exists
        }
        XCTAssertEqual(isOn(watchFolders), false, "The switch should read as off")

        relaunch()
        app.buttons["Settings"].click()

        let again = app.switches.element(boundBy: 0)
        XCTAssertTrue(again.waitForExistence(timeout: 15))
        waitUntil("The folder-watching preference did not survive the relaunch") {
            self.isOn(again) == false
        }
        XCTAssertTrue(
            app.staticTexts
                .matching(NSPredicate(format: "value CONTAINS %@", "Rescan by hand"))
                .firstMatch.exists,
            "The caption should still describe the saved setting")
    }
}
