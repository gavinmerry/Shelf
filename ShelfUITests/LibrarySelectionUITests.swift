import XCTest

/// Picking a project in the Library table and reading it in the detail panel (DESIGN.md §3.1).
@MainActor
final class LibrarySelectionUITests: ShelfUITestCase {
    private let names = ["Night Bus Home", "Copper Ridge"]

    func testClickingARowShowsThatProjectInTheDetailPanel() throws {
        try launchWithLibrary(projectNames: names)

        selectRow("Night Bus Home")

        XCTAssertTrue(
            detailPanel.waitForExistence(timeout: 10),
            "Clicking a row should open the detail panel")
        waitUntil("The detail panel should be showing Night Bus Home") {
            self.panelProject(among: self.names) == "Night Bus Home"
        }
        XCTAssertTrue(
            isRowSelected("Night Bus Home"),
            "The clicked row should read as selected")
        XCTAssertTrue(
            detailPanel.staticTexts["SAMPLES"].exists,
            "The panel should carry the Samples section")
        XCTAssertTrue(
            detailPanel.buttons["Open project page \(ShelfGlyph.arrowRight)"].exists,
            "The panel should offer the way through to the project page")
    }

    func testClickingASecondRowMovesTheDetailPanelToThatProject() throws {
        try launchWithLibrary(projectNames: names)

        selectRow("Night Bus Home")
        waitUntil("The detail panel should be showing Night Bus Home") {
            self.panelProject(among: self.names) == "Night Bus Home"
        }

        selectRow("Copper Ridge")

        waitUntil("The detail panel should follow the selection to Copper Ridge") {
            self.panelProject(among: self.names) == "Copper Ridge"
        }
        XCTAssertTrue(isRowSelected("Copper Ridge"))
        XCTAssertFalse(
            isRowSelected("Night Bus Home"),
            "Selecting another project should deselect the first")
    }

    /// KNOWN FAILURE, deliberately left asserted. Clicking a row selects it but does not give
    /// the table keyboard focus, so arrow keys never reach it and the selection does not move.
    /// Observed with the key sent to the application, to the table element and to the window;
    /// ⌘R in the same run does start a scan, so key events do reach the app. Pressing ⇥ first
    /// moves focus to the *sidebar*, whose arrow keys then work — so the table is never the
    /// focused list after a click. Delete the `XCTExpectFailure` once that is fixed.
    func testArrowKeysMoveTheSelectionToTheNeighbouringProject() throws {
        let three = names + ["Velvet Tunnel"]
        try launchWithLibrary(projectNames: three)

        let ordered = rowOrder(of: three)
        selectRow(ordered[0])
        waitUntil("The detail panel should be showing \(ordered[0])") {
            self.panelProject(among: three) == ordered[0]
        }

            app.typeKey(.downArrow, modifierFlags: [])
            waitUntil("↓ should move the selection down to \(ordered[1])", timeout: 5) {
                self.isRowSelected(ordered[1]) && self.panelProject(among: three) == ordered[1]
            }

            app.typeKey(.upArrow, modifierFlags: [])
            waitUntil("↑ should move the selection back to \(ordered[0])", timeout: 5) {
                self.isRowSelected(ordered[0]) && self.panelProject(among: three) == ordered[0]
            }
    }

    /// A cold start on an already-indexed library arrives with a project in the panel, so the
    /// right-hand side of the window is never blank for no reason.
    func testRelaunchingArrivesWithAProjectAlreadySelected() throws {
        try launchWithLibrary(projectNames: names)

        relaunch()
        XCTAssertTrue(row(names[0]).waitForExistence(timeout: 60))

        XCTAssertTrue(
            detailPanel.waitForExistence(timeout: 15),
            "The detail panel should be showing without clicking anything")
        guard let shown = panelProject(among: names) else {
            return XCTFail("The detail panel is showing no project from the library")
        }
        XCTAssertTrue(
            isRowSelected(shown),
            "The row for \(shown) should be the selected one, since its panel is showing")
    }
}
