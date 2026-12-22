import XCTest

/// Proves the harness itself works: the app launches against a throwaway database and lands on
/// the first-run state rather than the user's real library.
final class LaunchUITests: ShelfUITestCase {
    func testLaunchesIntoFirstRunWithAnEmptyDatabase() {
        waitForLaunch()

        XCTAssertTrue(
            app.buttons["Library"].waitForExistence(timeout: 10),
            "The section navigation should be present")
        XCTAssertTrue(
            app.buttons["Add folder…"].exists,
            "An empty database should land on the first-run state")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: databaseURL.path),
            "The app should have created its database in the sandbox, not the real location")
    }
}
