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

    /// A second of quiet 44.1 kHz stereo, so the engine has something real to render. Generated
    /// rather than committed: the fixture deliberately has no bounces, and binary test assets rot.
    private func writeBounce(named name: String, intoProjectAt project: URL) throws {
        let sampleRate = 44_100
        let frames = sampleRate
        let channels = 2
        let bitsPerSample = 16
        let bytesPerFrame = channels * bitsPerSample / 8
        let dataBytes = frames * bytesPerFrame

        var wav = Data()
        func append(_ string: String) { wav.append(contentsOf: Array(string.utf8)) }
        func append32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { wav.append(contentsOf: $0) } }
        func append16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { wav.append(contentsOf: $0) } }

        append("RIFF"); append32(36 + dataBytes); append("WAVE")
        append("fmt "); append32(16); append16(1); append16(channels)
        append32(sampleRate); append32(sampleRate * bytesPerFrame)
        append16(bytesPerFrame); append16(bitsPerSample)
        append("data"); append32(dataBytes)

        // A quiet 220 Hz tone: silence can be optimised away, and a loud one is unpleasant if a
        // developer happens to run this with speakers on.
        for frame in 0..<frames {
            let phase = 2 * Double.pi * 220 * Double(frame) / Double(sampleRate)
            let value = Int16(sin(phase) * 1_200)
            for _ in 0..<channels {
                withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
            }
        }

        try wav.write(to: project.appendingPathComponent(name))
    }
}
