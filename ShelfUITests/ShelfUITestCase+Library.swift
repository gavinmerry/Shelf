import XCTest

/// The repository, found from this file so the tests work from any checkout.
private let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()

private let fixtureProject = repositoryRoot
    .appendingPathComponent("fixtures/Triple Point - UKG Idea 2", isDirectory: true)

private let fixtureSetName = "Triple Point - UKG Idea 2.als"

// MARK: - Seeding a library

@MainActor
extension ShelfUITestCase {
    /// A throwaway library folder holding one copy of the fixture project per name. The name
    /// Shelf shows is the project folder's name, so this is how a test gets several distinct
    /// rows without inventing a second Live set.
    func makeLibrary(
        projectNames: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> URL {
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: fixtureProject.path),
            "Fixture missing at \(fixtureProject.path)", file: file, line: line)

        let library = sandboxURL.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        for name in projectNames {
            try FileManager.default.copyItem(
                at: fixtureProject,
                to: library.appendingPathComponent(name, isDirectory: true))
        }
        return library
    }

    /// Writes a quiet tone into a project folder, where the scanner finds it as a bounce
    /// (DESIGN.md §4.9: any audio file in the project folder outside `Samples/`).
    ///
    /// Generated rather than committed: the fixture deliberately has no bounces, and binary test
    /// assets rot. `modifiedAt` is how a test gets a deterministic newest-first order — two files
    /// written back to back can land in the same second, and the tab strip sorts on mtime.
    @discardableResult
    func writeBounce(
        named name: String,
        intoProjectAt project: URL,
        seconds: Double = 1,
        modifiedAt: Date? = nil
    ) throws -> URL {
        let sampleRate = 44_100
        let frames = Int(Double(sampleRate) * seconds)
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

        let url = project.appendingPathComponent(name)
        try wav.write(to: url)
        if let modifiedAt {
            try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
        }
        return url
    }

    /// Seeds a library and launches against it. Returns once its projects are in the table.
    @discardableResult
    func launchWithLibrary(
        projectNames: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> URL {
        let library = try makeLibrary(projectNames: projectNames, file: file, line: line)
        app.launchEnvironment["SHELF_LIBRARY_FOLDER"] = library.path
        waitForLaunch(file: file, line: line)
        for name in projectNames {
            XCTAssertTrue(
                projectTable.staticTexts[name].waitForExistence(timeout: 90),
                "The seeded project \(name) never appeared in the library table",
                file: file, line: line)
        }
        return library
    }

    /// Makes the fixture's five User Library samples unfindable, deterministically.
    ///
    /// The fixture references each of them twice: a `RelativePath` under the User Library root,
    /// and an absolute `Path` under the developer's own `~/Music/Ableton`. Both really exist on
    /// the Mac the fixture came from, so there the app resolves them and reports nothing missing,
    /// while a clean CI runner reports five. Rewriting the one path component both references
    /// share, in the test's own copy, is what makes "5 missing" true on every machine.
    ///
    /// The set is written back as plain XML, which `.als` parsing accepts.
    func breakUserLibrarySampleReferences(
        inProjectAt project: URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let set = project.appendingPathComponent(fixtureSetName)
        let xml = try gunzippedXML(at: set)
        let broken = xml.replacingOccurrences(
            of: "Samples/Splice/",
            with: "Samples/Splice-\(UUID().uuidString)/")
        XCTAssertNotEqual(
            broken, xml,
            "The fixture no longer references Samples/Splice, so this test is no longer forcing "
                + "samples to go missing", file: file, line: line)
        try broken.write(to: set, atomically: true, encoding: .utf8)
    }

    /// A second of quiet 44.1 kHz stereo, so the engine has something real to render. Generated
    /// rather than committed: the fixture deliberately has no bounces, and binary test assets rot.
    ///
    /// `amplitude` is out of `Int16.max`. The default is quiet enough not to startle a developer
    /// running the suite with speakers on; a test that wants visible peaks can ask for more.
    func writeBounce(named name: String, intoProjectAt project: URL, amplitude: Double = 1_200) throws {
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

        // A 220 Hz tone rather than silence, which can be optimised away.
        for frame in 0..<frames {
            let phase = 2 * Double.pi * 220 * Double(frame) / Double(sampleRate)
            let value = Int16(sin(phase) * amplitude)
            for _ in 0..<channels {
                withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
            }
        }

        try wav.write(to: project.appendingPathComponent(name))
    }

    private func gunzippedXML(at url: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        process.arguments = ["-c"]
        process.standardInput = try FileHandle(forReadingFrom: url)
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        // Drain before waiting: a 2 MB set fills the pipe buffer, which would deadlock a wait.
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let xml = String(data: data, encoding: .utf8) else {
            throw ShelfUITestError.couldNotReadSet(url.lastPathComponent)
        }
        return xml
    }
}

// MARK: - Finding things on screen

@MainActor
extension ShelfUITestCase {
    /// The Library table. Identified by the play button every row carries, because the table
    /// itself has no accessibility label and index order is not a promise.
    var projectTable: XCUIElement {
        app.outlines.containing(.button, identifier: "play.fill").firstMatch
    }

    var sidebar: XCUIElement { app.outlines["Library sections"] }

    /// The detail panel for the selected row.
    var detailPanel: XCUIElement { app.scrollViews["Selected project"] }

    /// The selected project's star rating. Found by its accessibility label rather than by
    /// element type, which depends on how the control represents itself.
    var ratingControl: XCUIElement {
        detailPanel.descendants(matching: .any).matching(identifier: "Rating").firstMatch
    }

    func row(_ name: String) -> XCUIElement { projectTable.staticTexts[name] }

    /// Clicks the fifth star of the selected project's rating, retrying against the value the
    /// control reports.
    ///
    /// One click is not always enough: on a loaded machine the panel can still be settling, and
    /// the fifth star is a small target at the right-hand end of a short control. Retrying
    /// against the real condition is deterministic, where a longer sleep only hides the race.
    /// Clicks the fifth star and waits until the control says so.
    ///
    /// **Never clicks a control that already reads five** (GitHub #72). The fifth star is a
    /// toggle — `rating = (rating == value) ? 0 : value` — so clicking it again *clears* the
    /// rating. The previous version clicked first and checked after, with a half-second sleep
    /// between tries, which made it a coin toss under load:
    ///
    /// 1. Click. The rating will become five, but the app has not applied it yet, so the value
    ///    still reads "Not rated".
    /// 2. Sleep, then click again — and *this* one toggles it back to nothing.
    /// 3. Read the value, which by now shows the five from step 1, and return satisfied.
    /// 4. Step 2's write lands. The project ends up unrated.
    ///
    /// Which is why `PersistenceUITests.testARatingSurvivesARelaunch` failed on `main` with
    /// "Not rated" — not a lost write, a test that un-rated the project on its way out.
    func rateFiveStars(file: StaticString = #filePath, line: UInt = #line) {
        let stars = ratingControl
        XCTAssertTrue(
            stars.waitForExistence(timeout: 10),
            "The panel should offer a star rating", file: file, line: line)

        let deadline = Date().addingTimeInterval(30)
        repeat {
            if isRatedFive(stars) { return }
            stars.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).click()
            // Wait for *this* click to be answered before considering another one. The write goes
            // through `AppModel.enqueueWrite`, so it is not instant, and a retry issued before the
            // first click lands is the toggle described above.
            let settle = Date().addingTimeInterval(5)
            while Date() < settle {
                if isRatedFive(stars) { return }
                usleep(100_000)
            }
        } while Date() < deadline

        XCTFail(
            "Clicking the fifth star never rated the project five; it reads "
                + "\(String(describing: stars.value))",
            file: file,
            line: line)
    }

    private func isRatedFive(_ stars: XCUIElement) -> Bool {
        (stars.value as? String) == "5 out of 5"
    }

    /// Clicks the row and waits until it is actually the selected one.
    ///
    /// A single click is not enough: rows reflow while the first scan finishes writing, so on a
    /// slow machine a click can land on a row that then moves out from under it. Retrying
    /// against the real condition is deterministic, where a longer sleep only hides the race.
    func selectRow(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let label = row(name)
        XCTAssertTrue(
            label.waitForExistence(timeout: 60),
            "No row for \(name)", file: file, line: line)

        let deadline = Date().addingTimeInterval(30)
        repeat {
            if label.isHittable { label.click() }
            if isRowSelected(name) {
                // Selecting a row is exactly when the detail panel is wanted, and on a narrow
                // window it is hidden behind Show details (GitHub #2). Done here rather than in
                // three dozen tests, and after the selection is confirmed so clicking the toolbar
                // does not fight the loop above. `isRowSelected` reads the table's own selection,
                // not the panel, so it is answerable either way.
                revealDetailPanelIfNarrow()
                return
            }
            Thread.sleep(forTimeInterval: 0.4)
        } while Date() < deadline

        XCTFail("Clicking the row for \(name) never selected it", file: file, line: line)
    }

    /// True when the row carrying this name is the selected one.
    func isRowSelected(_ name: String) -> Bool {
        projectTable.outlineRows.allElementsBoundByIndex.contains { row in
            row.isSelected && row.staticTexts[name].exists
        }
    }

    /// The project whose name the detail panel is showing, out of the names given.
    func panelProject(among names: [String]) -> String? {
        names.first { detailPanel.staticTexts[$0].exists }
    }

    /// The project names in the order their rows appear, top to bottom.
    func rowOrder(of names: [String]) -> [String] {
        names
            .map { ($0, row($0).frame.minY) }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// A `Toggle` reports its state as a number, a bool or a string depending on the control, so
    /// read it through one place rather than guessing at the call site. Nil means "not known yet".
    func isOn(_ element: XCUIElement) -> Bool? {
        switch element.value {
        case let flag as Bool: flag
        case let number as NSNumber: number.boolValue
        case let text as String: text == "1"
        default: nil
        }
    }

    func waitForAny(_ elements: [XCUIElement], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if elements.contains(where: { $0.exists }) { return true }
            usleep(200_000)
        } while Date() < deadline
        return false
    }

    func waitUntil(
        _ description: String,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line,
        condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return }
            usleep(200_000)
        } while Date() < deadline
        XCTFail(description, file: file, line: line)
    }
}

// MARK: - Reading what the app stored

@MainActor
extension ShelfUITestCase {
    /// Star ratings by project name, read from the app's own throwaway database.
    ///
    /// The star control is one accessibility element with no value (`StarRating` combines its
    /// children), so a rating cannot be read back through the interface at all — see the
    /// accessibility note in `PersistenceUITests`.
    func storedRatings() -> [String: Int] {
        let rows = query("select display_name, coalesce(rating, -1) from project;")
        return rows.reduce(into: [:]) { result, row in
            let parts = row.components(separatedBy: "|")
            guard parts.count == 2, let rating = Int(parts[1]), rating >= 0 else { return }
            result[parts[0]] = rating
        }
    }

    private func query(_ sql: String) -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = ["-readonly", databaseURL.path, sql]
        let output = Pipe()
        process.standardOutput = output
        guard (try? process.run()) != nil else { return [] }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        return (String(data: data, encoding: .utf8) ?? "")
            .split(separator: "\n")
            .map(String.init)
    }
}

enum ShelfUITestError: Error {
    case couldNotReadSet(String)
}

/// Glyphs the interface puts inside button titles and banner copy, so a query reads like the
/// control it is looking for.
enum ShelfGlyph {
    static let arrowRight = "\u{2192}"
    static let arrowLeft = "\u{2190}"
    /// U+2212, not a hyphen: the time readout uses the real minus sign.
    static let minus = "\u{2212}"
    static let leftQuote = "\u{201C}"
    static let rightQuote = "\u{201D}"
}

extension ShelfUITestCase {
    /// Search used to live only in the toolbar, which macOS collapses on a narrow screen, so this
    /// skipped. It now moves into the filter bar below the breakpoint and is reachable at every
    /// width, so there is nothing left to skip for (GitHub #2) — the name is kept so the two
    /// search tests read unchanged.
    @MainActor
    @discardableResult
    func launchWithLibraryThenRequireToolbar(
        projectNames: [String],
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> URL {
        try launchWithLibrary(projectNames: projectNames, file: file, line: line)
    }
}
