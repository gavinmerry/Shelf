import XCTest

/// Pressing play used to kill the app outright.
///
/// `BouncePlaybackEngine.installTap()` built its tap closure inside a `@MainActor` method, so the
/// closure inherited that isolation — but AVFAudio invokes a tap on its own realtime queue, and
/// the concurrency runtime trapped on the very first buffer
/// (`_dispatch_assert_queue_fail`, EXC_BREAKPOINT). Nothing caught it because no test had ever
/// played audio: the fixture project has no bounces.
final class PlaybackUITests: ShelfUITestCase {
    private let project = "Night Bus Home"

    @MainActor
    func testPressingPlayStartsTheBounceInsteadOfKillingTheApp() throws {
        let library = try makeLibrary(projectNames: [project])
        try writeBounce(
            named: "\(project) - mix v1.wav",
            intoProjectAt: library.appendingPathComponent(project, isDirectory: true))

        app.launchEnvironment["SHELF_LIBRARY_FOLDER"] = library.path
        waitForLaunch()
        XCTAssertTrue(
            app.staticTexts[project].waitForExistence(timeout: 60),
            "The seeded project should be indexed")

        let play = app.buttons["Play bounce of \(project)"]
        XCTAssertTrue(play.waitForExistence(timeout: 20), "The row should offer a play button")
        XCTAssertTrue(play.isEnabled, "A project with a bounce should have play enabled")
        play.click()

        // The tap fires on the first audio buffer, so the crash was immediate. Both of these
        // would fail if the app had died: the player bar needs a live app to appear at all.
        XCTAssertTrue(
            app.otherElements["Player"].waitForExistence(timeout: 20)
                || app.groups["Player"].waitForExistence(timeout: 5),
            "The player bar should appear once a bounce is loaded")

        // Long enough for several realtime tap callbacks: the crash hit on the first one.
        // Foreground vs background does not matter — the runner may hold focus — only that the
        // process is still alive, which it was not before the fix.
        // Long enough for several realtime tap callbacks: the crash hit on the first one.
        Thread.sleep(forTimeInterval: 3)
        XCTAssertNotEqual(app.state, .notRunning, "Shelf crashed during playback")
        XCTAssertTrue(window.exists, "The window should still be there")

        // And the waveform has to actually arrive. Asserting only that the spinner went away
        // would pass vacuously, because the idle slot is Color.clear — no spinner, no waveform.
        XCTAssertTrue(
            app.descendants(matching: .any)["Waveform"].waitForExistence(timeout: 60),
            "The waveform never appeared")
        XCTAssertFalse(
            app.descendants(matching: .any)["Measuring this bounce"].exists,
            "Still measuring after the waveform appeared")
    }
}
