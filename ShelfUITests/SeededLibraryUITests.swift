import XCTest

/// Proves the seeded-library seam: the app indexes a throwaway copy of the fixture and shows it.
final class SeededLibraryUITests: ShelfUITestCase {
    func testIndexesASeededLibraryAndShowsTheProject() throws {
        let library = try makeLibraryFromFixture()
        app.launchEnvironment["SHELF_LIBRARY_FOLDER"] = library.path
        waitForLaunch()

        let row = app.staticTexts["Triple Point - UKG Idea 2"]
        XCTAssertTrue(
            row.waitForExistence(timeout: 60),
            "The seeded fixture project should appear in the Library table")
    }
}
