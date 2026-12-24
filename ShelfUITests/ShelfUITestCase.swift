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

    /// Narrowed from "the full layout" to "the toolbar's trailing buttons" (GitHub #2).
    ///
    /// The Library now collapses deliberately: below `LibraryLayout.fullLayoutMinimumWidth` the
    /// detail panel comes off and returns on a **Show details** toggle, and search moves into the
    /// filter bar where it is always visible. So the two search tests need no skip at all any
    /// more, and the two panel tests reveal the panel instead of skipping — see
    /// `revealDetailPanelIfNarrow()`.
    ///
    /// What is *not* fixed is the toolbar's trailing group: **Back up** still folds into macOS's
    /// `»` overflow menu on a narrow window, and the reveal toggle this change adds makes that
    /// group one item busier. Only the two tests that assert on that button still skip, and they
    /// say so specifically rather than claiming the whole layout is unusable.
    func skipIfToolbarButtonsAreInTheOverflowMenu(
        _ required: CGFloat = 1_644,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let width = window.frame.width
        try XCTSkipIf(
            width < required,
            "Window is \(Int(width))pt wide; the toolbar folds its trailing buttons into the "
                + "overflow menu below about \(Int(required))pt",
            file: file, line: line)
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
