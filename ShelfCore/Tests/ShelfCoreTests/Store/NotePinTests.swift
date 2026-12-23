import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Note pins")
struct NotePinTests {
    private func makeBounce(
        _ database: ShelfDatabase,
        projectID: Int64,
        path: String = "/p/Bounces/mix.wav"
    ) async throws -> Int64 {
        try await database.write { db in
            var bounce = BounceRecord(projectID: projectID, path: path, duration: 360)
            try bounce.insert(db)
            return bounce.id ?? 0
        }
    }

    @Test func aPinIsStoredAndReadBack() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let bounceID = try await makeBounce(database, projectID: projectID)

            let pin = try await database.notePins.addPin(
                bounceID: bounceID, seconds: 84.5, text: "vocal is late here")

            #expect(pin.seconds == 84.5)
            #expect(pin.text == "vocal is late here")
            let pins = try await database.notePins.pins(bounceID: bounceID)
            #expect(pins.map(\.text) == ["vocal is late here"])
        }
    }

    /// The numbered markers are drawn in playback order, not in the order they were typed.
    @Test func pinsComeBackInPlaybackOrder() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let bounceID = try await makeBounce(database, projectID: projectID)

            try await database.notePins.addPin(bounceID: bounceID, seconds: 120, text: "third")
            try await database.notePins.addPin(bounceID: bounceID, seconds: 10, text: "first")
            try await database.notePins.addPin(bounceID: bounceID, seconds: 60, text: "second")

            #expect(try await database.notePins.pins(bounceID: bounceID).map(\.text)
                == ["first", "second", "third"])
        }
    }

    /// A click at the very start can land a pixel to the left of the waveform. Losing the note
    /// over a rounding error would be worse than moving it a few milliseconds.
    @Test func aClickJustOutsideTheWaveformStillLands() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let bounceID = try await makeBounce(database, projectID: projectID)

            let early = try await database.notePins.addPin(
                bounceID: bounceID, seconds: -0.4, text: "intro")
            #expect(early.seconds == 0)

            let late = try await database.notePins.addPin(
                bounceID: bounceID, seconds: 999, text: "outro", duration: 360)
            #expect(late.seconds == 360)
        }
    }

    @Test func textIsTrimmed() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let bounceID = try await makeBounce(database, projectID: projectID)
            let pin = try await database.notePins.addPin(
                bounceID: bounceID, seconds: 1, text: "  needs a fade \n")
            #expect(pin.text == "needs a fade")
        }
    }

    @Test func aPinCanBeEditedAndMovedAndRemoved() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let bounceID = try await makeBounce(database, projectID: projectID)
            let id = try #require(try await database.notePins.addPin(
                bounceID: bounceID, seconds: 10, text: "original").id)

            try await database.notePins.updatePin(id: id, text: "revised")
            try await database.notePins.movePin(id: id, toSeconds: 20)

            let pin = try #require(try await database.notePins.pins(bounceID: bounceID).first)
            #expect(pin.text == "revised")
            #expect(pin.seconds == 20)

            try await database.notePins.removePin(id: id)
            #expect(try await database.notePins.pinCount(bounceID: bounceID) == 0)
        }
    }

    @Test func editingAPinThatIsNotThereIsAnError() async throws {
        try await withTempDatabase { database in
            await #expect(throws: ShelfStoreError.unknownNotePin(id: 404)) {
                try await database.notePins.updatePin(id: 404, text: "nope")
            }
            await #expect(throws: ShelfStoreError.unknownNotePin(id: 404)) {
                try await database.notePins.movePin(id: 404, toSeconds: 1)
            }
        }
    }

    /// A pin is about one mix at one moment. Carrying it to the next bounce would leave it
    /// pointing at a timestamp that means something else.
    @Test func pinsBelongToOneBounceNotToTheProject() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let first = try await makeBounce(database, projectID: projectID, path: "/p/v1.wav")
            let second = try await makeBounce(database, projectID: projectID, path: "/p/v2.wav")

            try await database.notePins.addPin(bounceID: first, seconds: 30, text: "on v1")

            #expect(try await database.notePins.pinCount(bounceID: first) == 1)
            #expect(try await database.notePins.pinCount(bounceID: second) == 0)

            let grouped = try await database.notePins.pinsByBounce(projectID: projectID)
            #expect(grouped[first]?.count == 1)
            #expect(grouped[second] == nil)
        }
    }

    /// Pins are user data, but they describe a specific audio file — when that bounce is gone,
    /// so is the thing the note pointed at.
    @Test func deletingABounceTakesItsPinsWithIt() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let bounceID = try await makeBounce(database, projectID: projectID)
            try await database.notePins.addPin(bounceID: bounceID, seconds: 5, text: "here")

            try await database.write { db in
                try db.execute(sql: "DELETE FROM bounce WHERE id = ?", arguments: [bounceID])
            }

            #expect(try await database.notePins.pinCount(bounceID: bounceID) == 0)
        }
    }

    @Test func deletingAProjectTakesItsPinsWithIt() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let bounceID = try await makeBounce(database, projectID: projectID)
            try await database.notePins.addPin(bounceID: bounceID, seconds: 5, text: "here")

            try await database.library.deleteProject(id: projectID)

            #expect(try await database.notePins.pinCount(bounceID: bounceID) == 0)
        }
    }
}
