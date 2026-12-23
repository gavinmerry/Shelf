import Foundation
import Testing
@testable import ShelfCore

@Suite("What \"changed since backup\" means")
struct BackupChangeStateTests {
    private func facts(
        changed: Date?,
        confirmed: Date?,
        archived: Bool = false
    ) -> ProjectBackupFacts {
        ProjectBackupFacts(
            projectID: 1,
            folderPath: "/p/Night Bus Home",
            displayName: "Night Bus Home",
            latestContentChangeAt: changed,
            lastConfirmedAt: confirmed,
            isArchived: archived)
    }

    private let early = Date(timeIntervalSince1970: 1_000)
    private let late = Date(timeIntervalSince1970: 2_000)

    @Test func aChangeAfterTheLastConfirmationReadsAsChanged() {
        #expect(facts(changed: late, confirmed: early).changeState == .changed(at: late))
        #expect(facts(changed: late, confirmed: early).needsBackup)
    }

    @Test func aChangeBeforeTheLastConfirmationReadsAsBackedUp() {
        let state = facts(changed: early, confirmed: late).changeState
        #expect(state == .backedUp(at: late))
        #expect(!state.needsBackup)
        #expect(state.lastBackupAt == late)
    }

    /// Equal timestamps must not read as changed, or a project would re-run for ever.
    @Test func thesameInstantReadsAsBackedUp() {
        #expect(facts(changed: early, confirmed: early).changeState == .backedUp(at: early))
    }

    @Test func noConfirmationEverIsNeverBackedUp() {
        let state = facts(changed: late, confirmed: nil).changeState
        #expect(state == .neverBackedUp)
        #expect(state.needsBackup)
        #expect(state.lastBackupAt == nil)
    }

    /// With no evidence either way, the answer that costs a wasted walk beats the one that
    /// quietly skips a project for ever.
    @Test func noRecordedChangeTimeFallsToChangedNotToBackedUp() {
        let state = facts(changed: nil, confirmed: late).changeState
        #expect(state == .changed(at: nil))
        #expect(state.needsBackup)
    }

    /// §6.5 may have moved the original folder to the Bin: there is nothing left to back up.
    @Test func anArchivedProjectIsNeitherChangedNorBackedUp() {
        let state = facts(changed: late, confirmed: nil, archived: true).changeState
        #expect(state == .archived)
        #expect(!state.needsBackup)
    }

    /// A run that finds nothing changed writes no new row, so its only way to say "still
    /// identical, checked just now" is to stamp `verified_at` on the row it matched.
    @Test func theLastConfirmationPrefersVerifiedOverCreated() {
        let created = Date(timeIntervalSince1970: 100)
        let verified = Date(timeIntervalSince1970: 900)
        let row = SnapshotRecord(
            backupID: "b", destinationID: 1, createdAt: created,
            manifestPath: "m", contentDigest: "d", verifiedAt: verified)

        #expect(ProjectBackupFacts.lastConfirmed(row) == verified)

        var unverified = row
        unverified.verifiedAt = nil
        #expect(ProjectBackupFacts.lastConfirmed(unverified) == created)
        #expect(ProjectBackupFacts.lastConfirmed(nil) == nil)
    }

    @Test func theChangedCountIsWhatTheButtonSays() {
        let all = [
            facts(changed: late, confirmed: early),   // changed
            facts(changed: early, confirmed: late),   // backed up
            facts(changed: late, confirmed: nil),     // never
            facts(changed: late, confirmed: nil, archived: true),
        ]
        // Never-backed-up counts: a library with no backups showing "Back up 0 changed" would be
        // the one case where the button matters most.
        #expect(BackupSchedule.changedCount(all) == 2)
    }

    @Test func anAutomaticRunSkipsUnchangedAndArchivedProjects() {
        let changed = facts(changed: late, confirmed: early)
        let unchanged = facts(changed: early, confirmed: late)
        let archived = facts(changed: late, confirmed: nil, archived: true)

        let daily = BackupSchedule.projects(
            needingBackupFrom: [changed, unchanged, archived], for: .daily)
        #expect(daily.count == 1)

        // A manual run over everything still never visits an archived project.
        let manual = BackupSchedule.projects(
            needingBackupFrom: [changed, unchanged, archived], for: .manual)
        #expect(!manual.contains { $0.isArchived })
    }
}

@Suite("When a backup run is due")
struct BackupScheduleDecisionTests {
    private let london = TimeZone(identifier: "Europe/London")!

    /// 2026-12-23 in London: 00:00 UTC is 00:00 local (GMT in December).
    private func at(_ hour: Int, _ minute: Int = 0) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 23
        components.hour = hour
        components.minute = minute
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = london
        return calendar.date(from: components)!
    }

    private let policy = BackupSchedulePolicy(
        runsDaily: true, dailyTime: BackupDailyTime(hour: 7, minute: 0))

    @Test func theDailyRuleCanBeSwitchedOff() {
        var off = policy
        off.runsDaily = false
        #expect(BackupSchedule.dailyDecision(
            now: at(9), lastRunAt: nil, policy: off, timeZone: london) == .off)
    }

    @Test func aRunIsDueOnceTheTimeHasPassedAndHasNotRunToday() {
        let decision = BackupSchedule.dailyDecision(
            now: at(9), lastRunAt: nil, policy: policy, timeZone: london)
        // Filed as the 07:00 run even though it started at 09:00.
        #expect(decision == .due(scheduledFor: at(7)))
    }

    @Test func aRunIsNotDueBeforeItsTime() {
        let decision = BackupSchedule.dailyDecision(
            now: at(6, 59), lastRunAt: nil, policy: policy, timeZone: london)
        #expect(decision == .notUntil(at(7)))
    }

    /// The thing a daily rule must never do.
    @Test func aRunDoesNotFireTwiceInOneDay() {
        let decision = BackupSchedule.dailyDecision(
            now: at(9), lastRunAt: at(7, 1), policy: policy, timeZone: london)
        if case .due = decision {
            Issue.record("fired twice in one day")
        }
    }

    @Test func yesterdaysRunDoesNotCountAsTodays() {
        let yesterday = at(7).addingTimeInterval(-24 * 60 * 60)
        let decision = BackupSchedule.dailyDecision(
            now: at(9), lastRunAt: yesterday, policy: policy, timeZone: london)
        #expect(decision == .due(scheduledFor: at(7)))
    }

    /// The time is one the user typed, so it means 07:00 wherever the Mac is.
    @Test func theDailyTimeIsLocalNotUTC() {
        let auckland = TimeZone(identifier: "Pacific/Auckland")!
        var components = DateComponents()
        components.year = 2026; components.month = 12; components.day = 23
        components.hour = 6; components.minute = 59
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = auckland
        let justBefore = calendar.date(from: components)!

        let decision = BackupSchedule.dailyDecision(
            now: justBefore, lastRunAt: nil, policy: policy, timeZone: auckland)
        if case .due = decision { Issue.record("fired before 07:00 local") }
    }

    // MARK: - Live quits

    @Test func quittingLiveStartsARun() {
        #expect(BackupSchedule.quitDecision(
            now: at(9), lastRunAt: nil, policy: policy) == .due)
    }

    @Test func theQuitRuleCanBeSwitchedOff() {
        var off = policy
        off.backsUpWhenLiveQuits = false
        #expect(BackupSchedule.quitDecision(now: at(9), lastRunAt: nil, policy: off) == .off)
    }

    /// A crash-and-relaunch, or two Live windows closed in a row, fires the notification twice
    /// within seconds; the second run would fight the first over the same files for no new bytes.
    @Test func aSecondQuitMomentsLaterIsIgnored() {
        let policy = BackupSchedulePolicy(minimumQuitInterval: 60)
        let first = at(9)
        let decision = BackupSchedule.quitDecision(
            now: first.addingTimeInterval(5), lastRunAt: first, policy: policy)
        #expect(decision == .tooSoon(nextAt: first.addingTimeInterval(60)))
    }

    @Test func aQuitAfterTheGuardIntervalRunsAgain() {
        let policy = BackupSchedulePolicy(minimumQuitInterval: 60)
        let first = at(9)
        #expect(BackupSchedule.quitDecision(
            now: first.addingTimeInterval(61), lastRunAt: first, policy: policy) == .due)
    }

    /// A clock moved backwards must block for at most one interval, not for ever.
    @Test func aLastRunInTheFutureBlocksForAtMostOneInterval() {
        let policy = BackupSchedulePolicy(minimumQuitInterval: 60)
        let future = at(10)
        let decision = BackupSchedule.quitDecision(now: at(9), lastRunAt: future, policy: policy)
        #expect(decision == .tooSoon(nextAt: future.addingTimeInterval(60)))
    }

    @Test func theShippedPolicyIsTheOneTheMockupShows() {
        let standard = BackupSchedulePolicy.standard
        #expect(standard.backsUpWhenLiveQuits)
        #expect(standard.runsDaily)
        #expect(standard.dailyTime.description == "07:00")
    }
}

@Suite("The daily time")
struct BackupDailyTimeTests {
    @Test func itReadsAsTheUserTypedIt() {
        #expect(BackupDailyTime(hour: 7, minute: 0).description == "07:00")
        #expect(BackupDailyTime(hour: 23, minute: 5).description == "23:05")
    }

    @Test func itSortsByTimeOfDay() {
        #expect(BackupDailyTime(hour: 2, minute: 0) < BackupDailyTime(hour: 7, minute: 0))
        #expect(BackupDailyTime(hour: 7, minute: 0) < BackupDailyTime(hour: 7, minute: 30))
    }

    @Test func itRoundTripsThroughCodable() throws {
        let time = BackupDailyTime(hour: 7, minute: 30)
        let data = try JSONEncoder().encode(time)
        #expect(try JSONDecoder().decode(BackupDailyTime.self, from: data) == time)
    }
}
