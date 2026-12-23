import Foundation
import Testing
@testable import ShelfCore

@Suite("Naming the folder a restore writes into")
struct RestoreFolderNameTests {
    private let utc = TimeZone(secondsFromGMT: 0)!

    /// Builds the instant from calendar fields so a test reads as a date rather than an epoch
    /// number. The code under test does the reverse, with its own fixed Gregorian calendar.
    private func instant(
        _ year: Int, _ month: Int, _ day: Int,
        _ hour: Int = 12, _ minute: Int = 0,
        in timeZone: TimeZone
    ) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return try #require(calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func name(
        _ displayName: String,
        _ date: Date,
        _ timeZone: TimeZone? = nil,
        attempt: Int = 1
    ) -> String {
        RestoreFolderName.make(
            displayName: displayName,
            restoredOn: date,
            timeZone: timeZone ?? utc,
            attempt: attempt)
    }

    // MARK: - The shape DESIGN.md §5 asks for

    @Test func aRestoreIsNamedAfterTheProjectAndTheDay() throws {
        let date = try instant(2026, 11, 2, in: utc)
        #expect(name("Night Bus Home", date) == "Night Bus Home (restored 2 Nov)")
    }

    /// No zero padding, and no locale could make it `02/11` or `November 2`.
    @Test func theDayIsNotPadded() throws {
        #expect(name("P", try instant(2026, 11, 1, in: utc)) == "P (restored 1 Nov)")
        #expect(name("P", try instant(2026, 11, 9, in: utc)) == "P (restored 9 Nov)")
        #expect(name("P", try instant(2026, 11, 10, in: utc)) == "P (restored 10 Nov)")
        #expect(name("P", try instant(2026, 12, 31, in: utc)) == "P (restored 31 Dec)")
    }

    @Test func everyMonthHasAnEnglishAbbreviation() throws {
        let expected = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
                        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        for month in 1...12 {
            let date = try instant(2026, month, 15, in: utc)
            #expect(name("P", date) == "P (restored 15 \(expected[month - 1]))")
        }
    }

    /// The zone is injected because it is the one thing that genuinely varies: the same instant is
    /// two different days either side of midnight, and the user means their own day.
    @Test func theTimeZoneDecidesWhichDayItIs() throws {
        let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))
        let lateInLondon = try instant(2026, 11, 2, 23, 30, in: utc)

        #expect(name("P", lateInLondon) == "P (restored 2 Nov)")
        #expect(name("P", lateInLondon, auckland) == "P (restored 3 Nov)")
    }

    // MARK: - A second restore on the same day

    @Test func aSecondRestoreOnTheSameDayGetsACounter() throws {
        let date = try instant(2026, 11, 2, in: utc)
        #expect(name("Night Bus Home", date, attempt: 2) == "Night Bus Home (restored 2 Nov) 2")
        #expect(name("Night Bus Home", date, attempt: 3) == "Night Bus Home (restored 2 Nov) 3")
    }

    /// The counter sits outside the parenthetical, so `(restored <day> <month>)` keeps one shape
    /// whichever restore it is.
    @Test func theCounterNeverChangesTheParenthetical() throws {
        let date = try instant(2026, 11, 2, in: utc)
        for attempt in 1...RestoreRunner.maximumNameAttempts {
            #expect(name("P", date, attempt: attempt).hasPrefix("P (restored 2 Nov)"))
        }
    }

    // MARK: - A display name is untrusted text too

    /// The name comes out of a manifest, which came off disk. `../..` in a display name would put
    /// the restore somewhere the user never pointed at.
    @Test func aDisplayNameCannotBecomeMoreThanOneComponent() throws {
        let date = try instant(2026, 11, 2, in: utc)

        #expect(name("../../Library", date) == "-..-Library (restored 2 Nov)")
        #expect(name("Night/Bus: Home", date) == "Night-Bus- Home (restored 2 Nov)")
        #expect(!name("a/b", date).contains("/"))
    }

    @Test func aNameThatSanitisesAwayFallsBackToSomethingReadable() throws {
        let date = try instant(2026, 11, 2, in: utc)

        #expect(name("", date) == "Restored project (restored 2 Nov)")
        #expect(name("..", date) == "Restored project (restored 2 Nov)")
        #expect(name("   ", date) == "Restored project (restored 2 Nov)")
    }

    /// A restored project the user cannot see in Finder is indistinguishable from one that was
    /// never restored.
    @Test func aLeadingDotIsRemovedSoTheFolderIsVisible() throws {
        let date = try instant(2026, 11, 2, in: utc)
        #expect(name(".hidden", date) == "hidden (restored 2 Nov)")
    }

    @Test func controlCharactersAreDropped() throws {
        let date = try instant(2026, 11, 2, in: utc)
        #expect(name("Night\u{0}Bus\nHome", date) == "NightBusHome (restored 2 Nov)")
    }

    /// Over 255 bytes and `createDirectory` fails, which the runner would report as "that name is
    /// taken" when nothing of the sort is true.
    @Test func aVeryLongNameIsTruncatedToOnePathComponentsWorthOfBytes() throws {
        let date = try instant(2026, 11, 2, in: utc)

        let ascii = name(String(repeating: "x", count: 400), date)
        #expect(ascii.utf8.count <= RestoreFolderName.maximumNameBytes)
        #expect(ascii.hasSuffix(" (restored 2 Nov)"))

        // Whole characters only: a truncated name is never half a multi-byte scalar.
        let emoji = name(String(repeating: "🥁", count: 200), date, attempt: 12)
        #expect(emoji.utf8.count <= RestoreFolderName.maximumNameBytes)
        #expect(emoji.hasSuffix(" (restored 2 Nov) 12"))
        #expect(!emoji.unicodeScalars.contains { $0.value == 0xFFFD })
    }
}
