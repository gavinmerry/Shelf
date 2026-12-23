import Foundation
import ShelfCore
import Testing
@testable import Shelf

/// What had to change to connect the note-pin store to the player (GitHub #46).
///
/// The store, the records and the three views were all written and tested in Phase 3 and simply
/// were not connected: a pin belongs to a `bounce` row (`note_pin.bounce_id`) and `BouncePanelItem`
/// was keyed by `URL` and carried no id, so the panel had nothing to load or add against.
///
/// The view itself is not under test here — the interesting parts are the id carried through from
/// the database, and that a file with no row cannot be pinned, which is what stops the panel
/// offering a control that cannot work.
@Suite("Note pin wiring")
struct NotePinWiringTests {
    private func makeDatabase() throws -> (ShelfDatabase, URL) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-pin-wiring-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try ShelfDatabase(fileURL: folder.appendingPathComponent("library.db")), folder)
    }

    /// Rows inserted directly rather than through the indexer: what is under test is the id making
    /// it from a `bounce` row to a `BouncePanelItem` and back, not how the row got there.
    private func makeProject(_ database: ShelfDatabase) async throws -> Int64 {
        try await database.write { db in
            var project = ProjectRecord(
                folderPath: "/tmp/Night Bus Home", displayName: "Night Bus Home")
            try project.insert(db)
            return project.id ?? 0
        }
    }

    private func makeBounce(
        _ database: ShelfDatabase, projectID: Int64, path: String, mtime: Double
    ) async throws -> Int64 {
        try await database.write { db in
            var bounce = BounceRecord(
                projectID: projectID, path: path, size: 1, mtime: mtime, duration: 360)
            try bounce.insert(db)
            return bounce.id ?? 0
        }
    }

    // MARK: - The id the panel needs

    @Test("A bounce built from a database row carries that row's id")
    func anItemFromARecordCarriesItsID() {
        let record = BounceRecord(
            id: 42,
            projectID: 7,
            path: "/tmp/Night Bus Home/mix v4.wav",
            size: 1_024,
            mtime: 1_700_000_000)

        let item = BouncePanelItem(record: record)
        #expect(item.bounceID == 42)
        #expect(item.title == "mix v4")
    }

    /// The player bar and the previews build items straight from a URL. A nil id is the honest
    /// answer for a file the indexer has not seen, and it switches pinning off rather than
    /// offering a button that cannot write anywhere.
    @Test("A bounce built from a bare URL has no id, so it cannot be pinned")
    func anItemFromAURLHasNoID() {
        let item = BouncePanelItem(url: URL(fileURLWithPath: "/tmp/loose.wav"))
        #expect(item.bounceID == nil)
    }

    /// Identity stays the URL deliberately: a rescan that renumbers rows must not look to SwiftUI
    /// like every tab was replaced, which would reset the selection on every scan.
    @Test("Two items for the same file are the same item, whatever their ids")
    func identityIsThePathNotTheRow() {
        let url = URL(fileURLWithPath: "/tmp/Night Bus Home/mix v4.wav")
        let first = BouncePanelItem(url: url, bounceID: 1)
        let second = BouncePanelItem(url: url, bounceID: 2)

        #expect(first.id == second.id)
        // They are still not *equal* — the id is real data, and a changed id should redraw the
        // panel's pin list even though the tab strip's identity is unchanged.
        #expect(first != second)
    }

    @Test("Sorting newest-first keeps each row's id with its own file")
    func idsSurviveSorting() {
        let older = BounceRecord(
            id: 1, projectID: 7, path: "/tmp/p/mix v3.wav", size: 1, mtime: 1_000)
        let newer = BounceRecord(
            id: 2, projectID: 7, path: "/tmp/p/mix v4.wav", size: 1, mtime: 2_000)

        let items = BouncePanelItem.items(from: [older, newer])
        #expect(items.map(\.bounceID) == [2, 1], "Newest first, with ids following their files")
        #expect(items.map(\.title) == ["mix v4", "mix v3"])
    }

    // MARK: - Round trip through the real store

    @Test("A pin added against a bounce row reads back on that row only")
    func pinsRoundTripAgainstTheRowTheItemNames() async throws {
        let (database, folder) = try makeDatabase()
        defer { try? FileManager.default.removeItem(at: folder) }

        let projectID = try await makeProject(database)
        let first = try await makeBounce(
            database, projectID: projectID, path: "/tmp/Night Bus Home/mix v4.wav", mtime: 2_000)
        let second = try await makeBounce(
            database, projectID: projectID, path: "/tmp/Night Bus Home/mix v3.wav", mtime: 1_000)

        let records = try await database.library.bounces(projectID: projectID)
        let items = BouncePanelItem.items(from: records)
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.bounceID != nil }, "Every indexed bounce should carry its id")

        // Exactly what the panel does: find the selected item, take its id, write through the store.
        let selected = try #require(items.first { $0.title == "mix v4" })
        let bounceID = try #require(selected.bounceID)
        #expect(bounceID == first)

        let pins = database.notePins
        _ = try await pins.addPin(bounceID: bounceID, seconds: 12.5, text: "kick too boomy")

        #expect(try await pins.pins(bounceID: first).map(\.text) == ["kick too boomy"])
        #expect(
            try await pins.pins(bounceID: second).isEmpty,
            "A pin belongs to one bounce, not to the project")
    }

    /// The panel passes the duration so the store clamps as well. An option-click on the very edge
    /// of the waveform must not write a pin past the end of the file.
    @Test("A pin past the end of the bounce is clamped to the end")
    func aPinBeyondTheEndIsClamped() async throws {
        let (database, folder) = try makeDatabase()
        defer { try? FileManager.default.removeItem(at: folder) }

        let projectID = try await makeProject(database)
        let bounceID = try await makeBounce(
            database, projectID: projectID, path: "/tmp/Night Bus Home/mix v4.wav", mtime: 1)

        let pins = database.notePins
        _ = try await pins.addPin(
            bounceID: bounceID, seconds: 9_999, text: "past the end", duration: 100)
        _ = try await pins.addPin(
            bounceID: bounceID, seconds: -5, text: "before the start", duration: 100)

        let stored = try await pins.pins(bounceID: bounceID)
        #expect(stored.map(\.seconds) == [0, 100], "Both ends clamp, and they come back in order")
    }
}

/// Where colliding markers go (GitHub #56).
///
/// Pure positions in, row indices out — so the packing is a test rather than something you have to
/// squint at on a waveform.
@Suite("Note pin marker rows")
struct NotePinLayoutTests {
    @Test("Markers far apart all sit on the top row")
    func spacedMarkersShareARow() {
        let rows = NotePinLayout.rows(forPositions: [0, 50, 100, 400])
        #expect(rows == [0, 0, 0, 0])
    }

    /// The case from the issue: two notes within a marker's width of each other.
    @Test("A colliding marker steps down a row")
    func collidingMarkersStagger() {
        // 10pt apart, against a 22pt minimum.
        let rows = NotePinLayout.rows(forPositions: [100, 110])
        #expect(rows == [0, 1], "The second must not land on top of the first")
    }

    /// Three in a cluster need three rows; the fourth, clear of them, returns to the top.
    @Test("A cluster grows downward and then releases")
    func aClusterGrowsAndReleases() {
        let rows = NotePinLayout.rows(forPositions: [100, 105, 110, 400])
        #expect(rows == [0, 1, 2, 0], "Row 0 is free again once there is room on it")
    }

    /// Only grows where notes actually cluster — a later marker reuses the topmost row that has
    /// space rather than continuing downward.
    @Test("A marker takes the topmost row with room, not the next one down")
    func reusesTheTopmostFreeRow() {
        //        0    1      2 (clear of 0 but not of 1)
        let rows = NotePinLayout.rows(forPositions: [100, 110, 130])
        #expect(rows == [0, 1, 0], "130 is 30 from 100, so row 0 has room")
    }

    @Test("Exactly the minimum spacing counts as clear")
    func theBoundaryIsInclusive() {
        let rows = NotePinLayout.rows(
            forPositions: [100, 100 + NotePinLayout.minimumSpacing])
        #expect(rows == [0, 0])
    }

    @Test("Nothing to lay out is not a crash")
    func emptyIsEmpty() {
        #expect(NotePinLayout.rows(forPositions: []).isEmpty)
        #expect(NotePinLayout.rows(forPositions: [42]) == [0])
    }

    /// Identical timestamps are legal — two notes on the same moment — and must each stay clickable.
    @Test("Markers at the same position each get their own row")
    func identicalPositionsAllStagger() {
        let rows = NotePinLayout.rows(forPositions: [100, 100, 100])
        #expect(rows == [0, 1, 2])
    }
}
