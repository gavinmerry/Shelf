import XCTest

/// The star rating has to be readable, not only clickable.
///
/// Rating a project is one of the few things in Shelf a rescan cannot recreate, and a control
/// that reports no value cannot be read by VoiceOver, by this suite, or by anything else driving
/// the interface.
@MainActor
final class StarRatingUITests: ShelfUITestCase {
    private let project = "Night Bus Home"

    func testTheRatingIsReadableThroughTheInterface() throws {
        try launchWithLibrary(projectNames: [project])
        selectRow(project)
        XCTAssertTrue(detailPanel.waitForExistence(timeout: 10))

        let stars = ratingControl
        XCTAssertTrue(stars.waitForExistence(timeout: 10), "The panel should offer a star rating")
        XCTAssertEqual(
            stars.value as? String, "Not rated",
            "An unrated project should say so. The control reports: \(stars.debugDescription)")

        rateFiveStars()

        XCTAssertEqual(
            stars.value as? String, "5 out of 5",
            "Clicking the fifth star should read back as five. The control reports: "
                + stars.debugDescription)
    }
}
