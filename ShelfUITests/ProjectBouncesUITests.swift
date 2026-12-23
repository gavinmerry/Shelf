import XCTest

/// The transport, once it stopped being a Library-only feature.
///
/// Three things are checked here, in the order they were broken:
/// the player bar survives opening a project page (#7), the project page has a Bounces panel that
/// opens on the latest export (#6), and that panel can do more than play from zero (#9).
///
/// Every test seeds its own library and generates its own bounces: the fixture deliberately has
/// none (`fixtures/README.md`), and these must never touch a real project folder.
@MainActor
final class ProjectBouncesUITests: ShelfUITestCase {
    // MARK: - #7 The bar belongs to the window

    func testThePlayerBarStaysWhenYouOpenAProjectPage() throws {
        let project = "Night Bus Home"
        let library = try makeLibrary(projectNames: [project])
        try writeBounce(named: "mix v1.wav", intoProjectAt: library.appendingPathComponent(project, isDirectory: true))
        launch(withLibrary: library, waitingFor: [project])

        let play = app.buttons["Play bounce of \(project)"]
        XCTAssertTrue(play.waitForExistence(timeout: 30), "The row should offer a play button")
        play.click()
        XCTAssertTrue(
            playerBar.waitForExistence(timeout: 30),
            "The player bar should appear once a bounce is loaded")

        openProjectPage(project)

        // The bug: `RootView` swaps the whole screen when a project opens, so a bar attached to
        // the Library went with it — the audio kept playing with no transport and no way to pause
        // other than navigating back.
        XCTAssertTrue(
            playerBar.waitForExistence(timeout: 10),
            "The player bar should still be there on the project page")
        XCTAssertNotEqual(app.state, .notRunning, "Shelf is gone, so nothing here means anything")
    }

    // MARK: - #6 A Bounces panel that opens on the latest export

    func testTheProjectPageOpensOnTheNewestBounceAndListsTheOlderOnes() throws {
        let project = "Night Bus Home"
        let library = try makeLibrary(projectNames: [project])
        let folder = library.appendingPathComponent(project, isDirectory: true)
        try writeBounce(named: "rough v1.wav", intoProjectAt: folder, modifiedAt: daysAgo(9))
        try writeBounce(named: "mix v4.wav", intoProjectAt: folder, modifiedAt: daysAgo(0))
        launch(withLibrary: library, waitingFor: [project])
        openProjectPage(project)

        XCTAssertTrue(
            bounceTab("mix v4").waitForExistence(timeout: 30),
            "The project page should have a Bounces panel with a tab per bounce")
        XCTAssertTrue(bounceTab("rough v1").exists, "The older bounce should be reachable too")
        XCTAssertTrue(
            bounceTab("mix v4").isSelected,
            "The page should open on the newest bounce, not the first one on disk")
        XCTAssertFalse(bounceTab("rough v1").isSelected)

        bounceTab("rough v1").click()
        waitUntil("Clicking the older tab never selected it") {
            bounceTab("rough v1").isSelected && !bounceTab("mix v4").isSelected
        }
    }

    /// The selection is remembered per project. Held as a bare URL it would survive into the next
    /// project and only be corrected a frame later, when the new bounces arrived; `BounceSelection`
    /// makes the reset exact, and `BounceSelectionTests` pins that frame. What is checked here is
    /// the end state a user actually sees.
    func testOpeningASecondProjectDoesNotKeepTheFirstProjectsSelection() throws {
        let first = "Night Bus Home"
        let second = "Triple Point"
        let library = try makeLibrary(projectNames: [first, second])
        let firstFolder = library.appendingPathComponent(first, isDirectory: true)
        try writeBounce(named: "alpha v1.wav", intoProjectAt: firstFolder, modifiedAt: daysAgo(9))
        try writeBounce(named: "alpha v2.wav", intoProjectAt: firstFolder, modifiedAt: daysAgo(0))
        let secondFolder = library.appendingPathComponent(second, isDirectory: true)
        try writeBounce(named: "beta v1.wav", intoProjectAt: secondFolder, modifiedAt: daysAgo(9))
        try writeBounce(named: "beta v2.wav", intoProjectAt: secondFolder, modifiedAt: daysAgo(0))
        launch(withLibrary: library, waitingFor: [first, second])

        openProjectPage(first)
        XCTAssertTrue(bounceTab("alpha v1").waitForExistence(timeout: 30))
        bounceTab("alpha v1").click()
        waitUntil("Clicking the older tab never selected it") { bounceTab("alpha v1").isSelected }

        app.buttons["\(ShelfGlyph.arrowLeft) All projects"].click()
        openProjectPage(second)

        XCTAssertTrue(bounceTab("beta v2").waitForExistence(timeout: 30))
        waitUntil("The second project did not open on its own newest bounce") {
            bounceTab("beta v2").isSelected
        }
        XCTAssertFalse(bounceTab("beta v1").isSelected)
        XCTAssertFalse(
            bounceTab("alpha v1").exists,
            "The first project's bounces should be gone, not just unselected")
    }

    // MARK: - #9 More than play-and-scrub

    func testTheBouncesPanelCanSeekAndSaysWhereItIs() throws {
        let project = "Night Bus Home"
        let library = try makeLibrary(projectNames: [project])
        try writeBounce(
            named: "mix v1.wav",
            intoProjectAt: library.appendingPathComponent(project, isDirectory: true),
            seconds: 30)
        launch(withLibrary: library, waitingFor: [project])
        openProjectPage(project)

        // The readout only knows the length once the bounce has been measured.
        waitUntil("The panel never showed a position for the bounce", timeout: 90) {
            app.staticTexts["0:00 / 0:30"].exists
        }
        XCTAssertTrue(app.staticTexts["\(ShelfGlyph.minus)0:30 left"].exists, "and the time left")

        XCTAssertTrue(app.buttons["Jump to start"].exists)
        XCTAssertTrue(app.buttons["Loop"].exists)

        app.buttons["Forward 10 seconds"].click()
        waitUntil("Forward 10 seconds did not move the playhead") {
            app.staticTexts["0:10 / 0:30"].exists
        }

        app.buttons["Back 10 seconds"].click()
        waitUntil("Back 10 seconds did not move the playhead") {
            app.staticTexts["0:00 / 0:30"].exists
        }

        app.buttons["Forward 10 seconds"].click()
        waitUntil("Forward 10 seconds did not move the playhead the second time") {
            app.staticTexts["0:10 / 0:30"].exists
        }
        app.buttons["Jump to start"].click()
        waitUntil("Jump to start did not return to zero") {
            app.staticTexts["0:00 / 0:30"].exists
        }
    }

    /// Loop is the one control here that cannot be checked by reading a number: the proof is that
    /// the transport is still running well after a short bounce would have ended.
    func testLoopRestartsTheBounceInsteadOfStopping() throws {
        let project = "Night Bus Home"
        let library = try makeLibrary(projectNames: [project])
        try writeBounce(
            named: "mix v1.wav",
            intoProjectAt: library.appendingPathComponent(project, isDirectory: true),
            seconds: 2)
        launch(withLibrary: library, waitingFor: [project])
        openProjectPage(project)

        let loop = app.buttons["Loop"]
        XCTAssertTrue(loop.waitForExistence(timeout: 30), "The panel should offer Loop")
        XCTAssertFalse(loop.isSelected, "Loop should start off")
        loop.click()
        waitUntil("Loop never switched on") { loop.isSelected }

        app.buttons["Play"].firstMatch.click()
        // A runner with no usable output device cannot play anything, and there is then nothing
        // to loop. Skip rather than fail: a skip reports honestly, where a silent pass would not.
        try XCTSkipUnless(
            app.buttons["Pause"].firstMatch.waitForExistence(timeout: 10),
            "Playback never started on this machine")

        // Three times the bounce's length. Without the loop the engine stops at the end and every
        // transport goes back to reading "Play".
        Thread.sleep(forTimeInterval: 6)
        XCTAssertNotEqual(app.state, .notRunning, "Shelf crashed while looping")
        XCTAssertTrue(
            app.buttons["Pause"].firstMatch.exists,
            "A two-second bounce should still be playing six seconds in when Loop is on")
    }

    // MARK: - Helpers

    /// The window's player bar. Its container is an `otherElements` group on some macOS versions
    /// and a `groups` one on others, so it is matched across both.
    private var playerBar: XCUIElement {
        app.descendants(matching: .any)["Player"]
    }

    /// A tab in the Bounces strip. Matched on its leading title because the rest of the label is
    /// the written date, which is formatted for the machine's locale.
    private func bounceTab(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    private func daysAgo(_ days: Int) -> Date {
        Date().addingTimeInterval(-Double(days) * 24 * 60 * 60)
    }

    /// `launchWithLibrary` seeds the fixture itself, which would overwrite bounces written before
    /// launch — these tests seed first, then launch.
    private func launch(
        withLibrary library: URL,
        waitingFor projectNames: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        app.launchEnvironment["SHELF_LIBRARY_FOLDER"] = library.path
        waitForLaunch(file: file, line: line)
        for name in projectNames {
            XCTAssertTrue(
                projectTable.staticTexts[name].waitForExistence(timeout: 90),
                "The seeded project \(name) never appeared in the library table",
                file: file, line: line)
        }
    }

    private func openProjectPage(
        _ project: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        selectRow(project, file: file, line: line)
        XCTAssertTrue(detailPanel.waitForExistence(timeout: 15), file: file, line: line)
        // No `skipIfWindowTooNarrowForTheFullLayout` here. The window opens at its 1000pt
        // minimum, so that guard skips rather than runs on most screens — and what it protects
        // against, a clipped toolbar, is not on the path these tests take. The detail panel's
        // link is reachable at 1000pt; only the toolbar collapses.
        detailPanel.buttons["Open project page \(ShelfGlyph.arrowRight)"].click()
        // The breadcrumb, not "Show in Finder": the Library detail panel has one of those too,
        // so waiting on it would pass without ever leaving the table.
        XCTAssertTrue(
            app.buttons["\(ShelfGlyph.arrowLeft) All projects"].waitForExistence(timeout: 15),
            "The project page never opened", file: file, line: line)
    }
}
