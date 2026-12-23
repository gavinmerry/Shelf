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

    /// Skips when the window is too narrow for **the toolbar**, which macOS collapses into an
    /// overflow menu — putting search and the Phase 2 actions somewhere these tests cannot reach.
    /// A GitHub runner's screen is narrower than a laptop's, so skip rather than fail: a skip
    /// reports honestly, where a silent pass would not.
    ///
    /// It no longer guards the **detail panel**. The panel now collapses deliberately below
    /// `LibraryLayout.breakpoint` and is reachable through the Details toggle, so tests that need
    /// it call `revealDetailPanelIfCollapsed()` and run at any width (GitHub #2).
    ///
    /// The toolbar half of #2 is still open: the remaining callers are the two search tests and
    /// the toolbar Back up test, which need either the search field moved into the always-visible
    /// filter bar when narrow, or a helper that drives the overflow menu.
    func skipIfWindowTooNarrowForTheFullLayout(
        _ required: CGFloat = 1_300,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let width = window.frame.width
        try XCTSkipIf(
            width < required,
            "Window is \(Int(width))pt wide; the full layout needs about \(Int(required))pt",
            file: file, line: line)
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
