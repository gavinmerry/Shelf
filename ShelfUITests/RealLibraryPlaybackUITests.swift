import XCTest

/// Plays a bounce from the developer's real library, through the real formats on disk.
///
/// Off unless `SHELF_REAL_LIBRARY` names a folder, because it depends on what is on the machine.
/// It still uses a throwaway database, so it never touches the real one. The generated-tone test
/// in `PlaybackUITests` covers WAV on CI; this one is how you check mp3 and aiff, which is most
/// of what a real library actually holds.
final class RealLibraryPlaybackUITests: ShelfUITestCase {
    @MainActor
    func testPlayingARealBounceDoesNotCrash() throws {
        // Opt-in only. Indexing now analyses every bounce, and a real library is hours of audio:
        // in a Debug build that is minutes of work, which blows the test timeout and restarts the
        // runner, taking unrelated tests down with it. Run it deliberately:
        //   xcodebuild ... TEST_RUNNER_SHELF_REAL_LIBRARY_TESTS=1 \
        //     -only-testing:ShelfUITests/RealLibraryPlaybackUITests test
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SHELF_REAL_LIBRARY_TESTS"] == "1",
            "Set TEST_RUNNER_SHELF_REAL_LIBRARY_TESTS=1 to run against the real library")

        let root = ProcessInfo.processInfo.environment["SHELF_REAL_LIBRARY"]
            ?? "\(NSHomeDirectory())/Music/Ableton"
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: root),
            "No real library at \(root)")

        app.launchEnvironment["SHELF_LIBRARY_FOLDER"] = root
        waitForLaunch()

        // The first scan of a real library is slow; wait for it rather than guessing.
        let anyRow = app.staticTexts["CSC - P3"]
        XCTAssertTrue(anyRow.waitForExistence(timeout: 180), "The real library should index")

        let play = app.buttons["Play bounce of CSC - P3"]
        XCTAssertTrue(play.waitForExistence(timeout: 30), "That project has an mp3 bounce")
        XCTAssertTrue(play.isEnabled, "Play should be enabled for a project with a bounce")
        play.click()

        Thread.sleep(forTimeInterval: 5)
        XCTAssertNotEqual(app.state, .notRunning, "Shelf crashed playing a real bounce")
        XCTAssertTrue(window.exists, "The window should still be there")

        // Assert the waveform actually arrives. Checking only that the spinner went away passes
        // vacuously: the idle slot is Color.clear, which has no spinner and no waveform either.
        let waveform = app.descendants(matching: .any)["Waveform"]
        XCTAssertTrue(
            waveform.waitForExistence(timeout: 60),
            "The waveform never appeared — analysis runs at ~1000x realtime, so it should be "
                + "near-instant")
        XCTAssertFalse(
            app.descendants(matching: .any)["Measuring this bounce"].exists,
            "Still measuring after the waveform appeared")
    }
}
