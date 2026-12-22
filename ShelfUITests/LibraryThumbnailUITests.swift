import XCTest

/// The waveform preview in a Library row (DESIGN.md §3.1).
///
/// The row draws peaks the import analysed and stored; it never analyses anything itself. So this
/// is the whole chain: scan, analyse, persist, draw. Both halves matter — a row whose bounce has
/// been measured shows a waveform, and a project with no bounce shows nothing rather than a
/// spinner that cannot resolve.
final class LibraryThumbnailUITests: ShelfUITestCase {
    private let withBounce = "Night Bus Home"
    private let withoutBounce = "Quiet Sketch"

    @MainActor
    func testARowWithAnAnalysedBounceShowsAWaveformAndOneWithoutDoesNot() throws {
        let library = try makeLibrary(projectNames: [withBounce, withoutBounce])
        try writeBounce(
            named: "\(withBounce) - mix v1.wav",
            intoProjectAt: library.appendingPathComponent(withBounce, isDirectory: true))

        app.launchEnvironment["SHELF_LIBRARY_FOLDER"] = library.path
        waitForLaunch()
        for name in [withBounce, withoutBounce] {
            XCTAssertTrue(
                app.staticTexts[name].waitForExistence(timeout: 90),
                "The seeded project \(name) never appeared")
        }

        // The analysis runs in the background after the scan, so the thumbnail arrives late.
        let waveform = thumbnail(for: withBounce)
        XCTAssertTrue(
            waveform.waitForExistence(timeout: 120),
            "The row for \(withBounce) never showed a waveform preview")

        // Only meaningful because the assertion above passed: previews of this shape do appear,
        // so their absence here is the feature behaving, not the query being wrong.
        XCTAssertFalse(
            thumbnail(for: withoutBounce).exists,
            "A project with no bounce must not show a waveform preview")

        // And nothing is pretending to measure on the row's behalf.
        XCTAssertFalse(
            app.descendants(matching: .any)["Measuring this bounce"].exists,
            "The Library table must never start an analysis of its own")
    }

    private func thumbnail(for project: String) -> XCUIElement {
        app.descendants(matching: .any)["Waveform preview for \(project)"]
    }

    /// A second of quiet 44.1 kHz stereo tone, written rather than committed: the fixture
    /// deliberately has no bounces, and binary test assets rot.
    private func writeBounce(named name: String, intoProjectAt project: URL) throws {
        let sampleRate = 44_100
        let channels = 2
        let bytesPerFrame = channels * 2
        let dataBytes = sampleRate * bytesPerFrame

        var wav = Data()
        func append(_ text: String) { wav.append(contentsOf: Array(text.utf8)) }
        func append32(_ value: Int) {
            withUnsafeBytes(of: UInt32(value).littleEndian) { wav.append(contentsOf: $0) }
        }
        func append16(_ value: Int) {
            withUnsafeBytes(of: UInt16(value).littleEndian) { wav.append(contentsOf: $0) }
        }

        append("RIFF"); append32(36 + dataBytes); append("WAVE")
        append("fmt "); append32(16); append16(1); append16(channels)
        append32(sampleRate); append32(sampleRate * bytesPerFrame)
        append16(bytesPerFrame); append16(16)
        append("data"); append32(dataBytes)

        for frame in 0..<sampleRate {
            let phase = 2 * Double.pi * 220 * Double(frame) / Double(sampleRate)
            let value = Int16(sin(phase) * 6_000)
            for _ in 0..<channels {
                withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) }
            }
        }

        try wav.write(to: project.appendingPathComponent(name))
    }
}
