import Foundation
import Testing
@testable import ShelfCore

@Suite("Backup file names")
struct BackupFileNameTests {
    @Test func parsesLivesAutoBackupName() throws {
        let parsed = try #require(BackupFileName.parse("post_ben_ufo [2026-10-26 210033].als"))
        #expect(parsed.setName == "post_ben_ufo")
        #expect(parsed.stamp == BackupStamp(year: 2026, month: 10, day: 26, hour: 21, minute: 0, second: 33))
    }

    @Test func keepsBracketsThatBelongToTheSetName() throws {
        let parsed = try #require(
            BackupFileName.parse("Loop [take 2] [2026-12-19 193753].als")
        )
        #expect(parsed.setName == "Loop [take 2]")
        #expect(parsed.stamp.description == "2026-12-19 193753")
    }

    @Test(arguments: [
        "Triple Point - UKG Idea 2.als",
        "post_ben_ufo [2026-10-26].als",
        "post_ben_ufo [2026-13-26 210033].als",
        "post_ben_ufo [2026-10-26 2A0033].als",
        "[2026-10-26 210033].als",
        "post_ben_ufo 2026-10-26 210033.als",
    ])
    func rejectsNamesThatAreNotLiveBackups(_ name: String) {
        #expect(BackupFileName.parse(name) == nil)
    }

    @Test func orderingIsIndependentOfTimeZone() {
        let earlier = BackupStamp("2026-12-19 193732")
        let later = BackupStamp("2026-12-19 193753")
        #expect(earlier != nil)
        #expect(later != nil)
        #expect(earlier! < later!)
        #expect(BackupStamp("2026-10-26 210033")! < earlier!)
    }

    @Test func convertsToADateInAGivenZone() throws {
        let stamp = try #require(BackupStamp("2026-10-26 210033"))
        let utc = try #require(TimeZone(identifier: "UTC"))
        let date = try #require(stamp.date(in: utc))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        #expect(components.year == 2026)
        #expect(components.month == 10)
        #expect(components.day == 26)
        #expect(components.hour == 21)
        #expect(components.minute == 0)
        #expect(components.second == 33)
    }
}
