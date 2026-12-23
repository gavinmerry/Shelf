import Foundation
import ShelfCore
import Testing
@testable import Shelf

/// The destination card's schedule line (DESIGN.md §11, GitHub #18).
@Suite("Backup destination wording")
struct BackupTextScheduleTests {
    private let sevenAM = BackupSchedulePolicy.standard

    /// What ships: both rules on, so the card names both.
    @Test func bothRulesAreNamed() {
        #expect(BackupText.schedule(sevenAM, useForBackups: true)
            == "Backed up daily at 07:00 and when Live quits")
    }

    @Test func eachRuleOnItsOwn() {
        var dailyOnly = sevenAM
        dailyOnly.backsUpWhenLiveQuits = false
        #expect(BackupText.schedule(dailyOnly, useForBackups: true) == "Backed up daily at 07:00")

        var quitOnly = sevenAM
        quitOnly.runsDaily = false
        #expect(BackupText.schedule(quitOnly, useForBackups: true)
            == "Backed up when Live quits")
    }

    /// Shelf never invents a schedule. With both rules off the card says what is actually true.
    @Test func noRuleSaysSo() {
        var nothing = sevenAM
        nothing.runsDaily = false
        nothing.backsUpWhenLiveQuits = false
        #expect(BackupText.schedule(nothing, useForBackups: true) == "Backed up only when you ask")
    }

    /// An archives-only folder has no schedule, and the mockup's per-card time is exactly the
    /// thing not to reinvent here.
    @Test func anArchivesOnlyDestinationHasNoScheduleLine() {
        #expect(BackupText.schedule(sevenAM, useForBackups: false) == nil)
    }

    @Test func theLineFollowsTheConfiguredTime() throws {
        var lateNight = sevenAM
        lateNight.dailyTime = try #require(BackupDailyTime("02:00"))
        #expect(BackupText.schedule(lateNight, useForBackups: true)
            == "Backed up daily at 02:00 and when Live quits")
    }

    /// The other half of GitHub #18: every destination marked for backups is written to, and the
    /// screen says so rather than leaving the per-card line to imply otherwise.
    @Test func theFootnoteSaysTheScheduleIsGlobal() {
        #expect(BackupText.scheduleIsGlobal.contains("every destination"))
        #expect(BackupText.scheduleIsGlobal.contains("Backup rules"))
    }
}
