import XCTest

/// The missing-samples warning (DESIGN.md §1.5, §3.1) — the one thing the Library screen exists
/// to tell you, and the regression nobody would notice until a set opened silent.
///
/// The fixture's five User Library samples are made unfindable in the test's own copy, because
/// the paths it carries really exist on the Mac it came from; see
/// `breakUserLibrarySampleReferences`.
@MainActor
final class MissingSamplesUITests: ShelfUITestCase {
    private let project = "Night Bus Home"

    /// The count of five is also the false-positive guard DESIGN.md §10 asks for: the same set
    /// references five samples that live in the project folder and are really there, so a
    /// resolver that flagged those too would say ten here, and a resolver that gave up on the
    /// whole set would say nothing at all.
    func testTheBannerNamesTheProjectWhoseSamplesAreMissing() throws {
        let library = try makeLibrary(projectNames: [project])
        try breakUserLibrarySampleReferences(inProjectAt: library.appendingPathComponent(project))
        app.launchEnvironment["SHELF_LIBRARY_FOLDER"] = library.path
        waitForLaunch()
        XCTAssertTrue(row(project).waitForExistence(timeout: 90))

        let banner = app.staticTexts.matching(
            NSPredicate(
                format: "value == %@",
                "5 samples are missing in \(ShelfGlyph.leftQuote)\(project)\(ShelfGlyph.rightQuote)")
        ).firstMatch
        XCTAssertTrue(
            banner.waitForExistence(timeout: 30),
            "The banner should name the project and the number of samples it cannot find")
        XCTAssertTrue(
            app.buttons["See which clips"].exists,
            "The banner should offer the way to the clips that are silent")

        waitUntil("The Samples cell should read 5 missing", timeout: 30) {
            self.projectTable.staticTexts["5 missing"].exists
        }
        XCTAssertFalse(
            projectTable.staticTexts["All found"].exists,
            "A project with missing samples must not also claim they were all found")

        selectRow(project)
        XCTAssertTrue(detailPanel.waitForExistence(timeout: 10))
        XCTAssertTrue(
            detailPanel.staticTexts["5 missing"].exists,
            "The detail panel should repeat the count")
        XCTAssertTrue(
            detailPanel.staticTexts["Live will open the set with those clips silent."].exists,
            "The panel should say what Live will do about it")
    }

    // Dismissing the banner is deliberately not automated: it lasts only until the next scan,
    // and the folder watcher starts one as soon as it notices the seeded copy, so the banner
    // legitimately comes back. Automating it needs a way to stop Shelf watching the folder.
}
