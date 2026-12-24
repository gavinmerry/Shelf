import XCTest

/// Base class for Shelf's UI tests.
///
/// Every test runs against a throwaway database in a temp folder. Pointing these at the real
/// one would edit the user's notes, tags, ratings and to-dos — the only data in Shelf that a
/// rescan cannot rebuild.
class ShelfUITestCase: XCTestCase {
    private(set) var app: XCUIApplication!
    private(set) var databaseURL: URL!
    private var sandbox: URL!

    override func setUp() {
        continueAfterFailure = false
        sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("shelf-uitest-\(UUID().uuidString)", isDirectory: true)
        databaseURL = sandbox.appendingPathComponent("library.db")
        app = makeApp()
    }

    override func tearDown() {
        app?.terminate()
        if let sandbox { try? FileManager.default.removeItem(at: sandbox) }
    }

    /// A fresh handle onto the same sandbox, so a test can relaunch and prove data persisted.
    func makeApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["SHELF_DATABASE_PATH"] = databaseURL.path
        return app
    }

    /// Relaunch against the same database. The whole point of several tests below.
    @discardableResult
    func relaunch() -> XCUIApplication {
        app.terminate()
        app = makeApp()
        app.launch()
        return app
    }

    var window: XCUIElement { app.windows.firstMatch }

    /// **Back up**, wherever it currently lives.
    ///
    /// On a wide window it is a toolbar item; on a narrow one it moves into the Library's filter
    /// bar rather than folding into the `»` overflow menu (GitHub #78), so there is no longer a
    /// width at which it is unreachable and nothing here has to skip. Matched by prefix because
    /// the label carries a count once the backup facts are read — "Back up 3 changed" is the same
    /// button as "Back up" (GitHub #59).
    @MainActor
    func backUpButton() -> XCUIElement {
        let exact = app.buttons["Back up"]
        if exact.exists { return exact }
        let counted = app.buttons.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Back up")).firstMatch
        return counted.exists ? counted : exact
    }

    /// Clicks **Show details** when the window is narrow enough to have hidden the detail panel.
    ///
    /// Safe to call on a wide window: the toggle only exists when the panel is collapsed, so this
    /// is a no-op there. The panel *pushes* the table narrower rather than floating over it, so
    /// revealing it does not put anything on top of the rows the interaction helpers click.
    @MainActor
    func revealDetailPanelIfNarrow() {
        let toggle = app.buttons["Show details"]
        guard toggle.exists else { return }
        toggle.click()
    }

    /// A throwaway library folder holding a copy of the test fixture. Never point a UI test at
    /// the real `~/Music/Ableton`: it is slow, it differs per machine, and Shelf must never be
    /// given the chance to write there.
    func makeLibraryFromFixture(file: StaticString = #filePath, line: UInt = #line) throws -> URL {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixture = repoRoot
            .appendingPathComponent("fixtures/Triple Point - UKG Idea 2", isDirectory: true)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: fixture.path),
            "Fixture missing at \(fixture.path)", file: file, line: line)

        let library = sandboxURL.appendingPathComponent("Library", isDirectory: true)
        let destination = library.appendingPathComponent(fixture.lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture, to: destination)
        return library
    }

    var sandboxURL: URL { sandbox }

    func waitForLaunch(file: StaticString = #filePath, line: UInt = #line) {
        app.launch()
        XCTAssertTrue(
            window.waitForExistence(timeout: 30),
            "The main window never appeared", file: file, line: line)
    }
}
