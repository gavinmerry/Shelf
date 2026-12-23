import Foundation
import Testing
@testable import ShelfCore

/// Dates in, verdicts out — so every boundary here is a timeline written out by hand rather than a
/// drive full of snapshots. Zones are fixed offsets rather than names (`Pacific/Auckland`) so a
/// future tzdata update cannot change what these tests mean.
@Suite("Snapshot retention")
struct SnapshotRetentionTests {
    private let utc = TimeZone.gmt

    /// `2026-12-23 18:00` read in `timeZone`.
    private func instant(_ text: String, in timeZone: TimeZone) throws -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return try #require(formatter.date(from: text), "unparsable test instant \(text)")
    }

    private func candidates(
        _ entries: [(String, String)],
        in timeZone: TimeZone
    ) throws -> [SnapshotRetention.Candidate] {
        try entries.map { .init(id: $0.0, createdAt: try instant($0.1, in: timeZone)) }
    }

    private func reasons(_ plan: SnapshotRetention.Plan) -> [String: SnapshotRetention.Reason] {
        Dictionary(uniqueKeysWithValues: plan.decisions.map { ($0.id, $0.reason) })
    }

    // MARK: - The daily window

    @Test func severalSnapshotsOnOneDayCollapseToTheNewest() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates([
                ("morning", "2026-12-23 09:00"),
                ("lunch", "2026-12-23 12:30"),
                ("evening", "2026-12-23 19:45"),
            ], in: utc),
            policy: .standard,
            now: try instant("2026-12-23 23:00", in: utc),
            timeZone: utc)

        #expect(plan.keptIDs == ["evening"])
        #expect(plan.droppedIDs == ["lunch", "morning"])
        #expect(reasons(plan)["evening"] == .newest)
        #expect(reasons(plan)["lunch"] == .supersededLaterThatDay)
    }

    // MARK: - Daily, then weekly, then for ever

    /// The worked example. `now` is Wednesday 23 December 2026 and the policy is `daily 3 · weekly 2`,
    /// so:
    ///
    /// - the daily window is 21–23 December, one kept per day;
    /// - the weekly window is the two weeks before it — Monday 14 to Sunday 20 December, and
    ///   Monday 7 to Sunday 13 — one kept per week;
    /// - 6 December and earlier is the keep-for-ever tail, which is left exactly as it is, *including*
    ///   both snapshots taken on 4 December.
    private var decemberTimeline: [(String, String)] {
        [
            ("d23-evening", "2026-12-23 18:00"),
            ("d23-morning", "2026-12-23 09:00"),
            ("d22", "2026-12-22 20:00"),
            ("d21", "2026-12-21 20:00"),
            ("d20", "2026-12-20 20:00"),
            ("d18", "2026-12-18 20:00"),
            ("d15", "2026-12-15 20:00"),
            ("d11", "2026-12-11 20:00"),
            ("d09", "2026-12-09 20:00"),
            ("d05", "2026-12-05 20:00"),
            ("d04-evening", "2026-12-04 20:00"),
            ("d04-morning", "2026-12-04 09:00"),
            ("n02", "2026-11-02 20:00"),
        ]
    }

    @Test func monthsOfSnapshotsThinToOnePerDayThenOnePerWeek() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates(decemberTimeline, in: utc),
            policy: .init(dailyCount: 3, weeklyCount: 2),
            now: try instant("2026-12-23 23:00", in: utc),
            timeZone: utc)

        #expect(plan.droppedIDs == ["d23-morning", "d18", "d15", "d09"])
        #expect(plan.keptIDs == [
            "d23-evening", "d22", "d21",            // one per day, 21–23 December
            "d20", "d11",                           // one per week, 7–20 December
            "d05", "d04-evening", "d04-morning", "n02",  // the tail, untouched
        ])
        #expect(reasons(plan)["d22"] == .newestOfItsDay)
        #expect(reasons(plan)["d20"] == .newestOfItsWeek)
        #expect(reasons(plan)["d15"] == .supersededLaterThatWeek)
        #expect(reasons(plan)["d04-morning"] == .olderThanTheWindows)
    }

    /// The point of the "forever" reading settled in DESIGN.md §11: past the weekly window nothing
    /// is thinned at all, so two snapshots from the same day in the tail both survive.
    @Test func everythingBeyondTheWeeklyWindowSurvivesUntouched() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates([
                ("spring-late", "2025-04-02 22:00"),
                ("spring-early", "2025-04-02 08:00"),
                ("same-week", "2025-04-01 08:00"),
                ("winter", "2025-01-19 08:00"),
            ], in: utc),
            policy: .standard,
            now: try instant("2026-12-23 23:00", in: utc),
            timeZone: utc)

        #expect(plan.dropped.isEmpty)
        #expect(plan.keptIDs.count == 4)
        #expect(reasons(plan)["spring-early"] == .olderThanTheWindows)
    }

    /// The windows are anchored on `now`, so a destination nobody has written to since last year is
    /// entirely in the tail. Keeping too much is the safe failure.
    @Test func aLongGapSinceTheLastBackupThinsNothing() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates(decemberTimeline, in: utc),
            policy: .standard,
            now: try instant("2028-05-01 09:00", in: utc),
            timeZone: utc)

        #expect(plan.dropped.isEmpty)
    }

    // MARK: - A week is Monday to Sunday

    /// Sunday 20 December and Tuesday 22 December are in different weeks; Monday 21 and Tuesday 22
    /// are in the same one. On a Sunday-first calendar — which is what `Calendar.current` gives a Mac
    /// set to the United States — the answer would be the other way round.
    @Test func weeksRunMondayToSundayWhateverTheMachinesLocaleSays() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates([
                ("tue-22", "2026-12-22 20:00"),
                ("mon-21", "2026-12-21 20:00"),
                ("sun-20", "2026-12-20 20:00"),
            ], in: utc),
            policy: .init(dailyCount: 1, weeklyCount: 4),
            now: try instant("2026-12-23 12:00", in: utc),
            timeZone: utc)

        #expect(plan.keptIDs == ["tue-22", "sun-20"])
        #expect(plan.droppedIDs == ["mon-21"])
    }

    // MARK: - The time zone is injected, not the machine's

    /// The same three instants, bucketed in two zones 13 hours apart. In UTC the first two are both
    /// 10 March, so the earlier one goes; thirteen hours east the second and third are both the 11th,
    /// so the middle one goes instead. Nothing about the machine enters into it.
    @Test func theInjectedTimeZoneDecidesWhereADayBegins() throws {
        let thirteenHoursEast = try #require(TimeZone(secondsFromGMT: 13 * 3600))
        let timeline = [
            ("late-on-the-11th", "2026-03-11 02:00"),
            ("late-on-the-10th", "2026-03-10 23:00"),
            ("early-on-the-10th", "2026-03-10 02:00"),
        ]
        let now = try instant("2026-03-11 12:00", in: utc)

        let inUTC = SnapshotRetention.plan(
            for: try candidates(timeline, in: utc), policy: .standard, now: now, timeZone: utc)
        let inTheEast = SnapshotRetention.plan(
            for: try candidates(timeline, in: utc), policy: .standard, now: now,
            timeZone: thirteenHoursEast)

        #expect(inUTC.droppedIDs == ["early-on-the-10th"])
        #expect(inTheEast.droppedIDs == ["late-on-the-10th"])
    }

    // MARK: - The safety rails

    @Test func theNewestIsNeverDroppedHoweverSmallThePolicy() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates([
                ("newest", "2026-12-23 19:00"),
                ("middle", "2026-12-23 13:00"),
                ("oldest", "2026-12-23 07:00"),
            ], in: utc),
            policy: .init(dailyCount: 1, weeklyCount: 0),
            now: try instant("2026-12-23 23:00", in: utc),
            timeZone: utc)

        #expect(plan.keptIDs == ["newest"])
        #expect(plan.decisions.first?.reason == .newest)
    }

    /// Zero is a number the user can type into the Backup rules panel. It means "this window has no
    /// width", not "delete the history".
    @Test func zeroDailyAndZeroWeeklyKeepsEverything() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates(decemberTimeline, in: utc),
            policy: .keepEverything,
            now: try instant("2026-12-23 23:00", in: utc),
            timeZone: utc)

        #expect(plan.dropped.isEmpty)
        #expect(plan.keptIDs.count == decemberTimeline.count)
    }

    /// Zero dailies with weeklies still configured leaves the weekly window running from today.
    @Test func zeroDailyStillThinsTheWeeklyWindow() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates([
                ("wed-23", "2026-12-23 18:00"),
                ("tue-22", "2026-12-22 18:00"),
                ("sun-20", "2026-12-20 18:00"),
            ], in: utc),
            policy: .init(dailyCount: 0, weeklyCount: 4),
            now: try instant("2026-12-23 23:00", in: utc),
            timeZone: utc)

        #expect(plan.keptIDs == ["wed-23", "sun-20"])
        #expect(plan.droppedIDs == ["tue-22"])
    }

    @Test func anEmptyListPlansNothing() {
        let plan = SnapshotRetention.plan(
            for: [], policy: .standard, now: Date(timeIntervalSince1970: 1_797_986_971), timeZone: utc)

        #expect(plan.decisions.isEmpty)
        #expect(plan.kept.isEmpty)
        #expect(plan.dropped.isEmpty)
    }

    /// Two snapshots written in the same second must not have their fate decided by the order the
    /// rows came back from SQLite.
    @Test func identicalTimestampsAreBrokenDeterministicallyByID() throws {
        let stamp = try instant("2026-12-23 18:00", in: utc)
        let forwards = SnapshotRetention.plan(
            for: [.init(id: "a", createdAt: stamp), .init(id: "b", createdAt: stamp)],
            policy: .standard, now: stamp, timeZone: utc)
        let backwards = SnapshotRetention.plan(
            for: [.init(id: "b", createdAt: stamp), .init(id: "a", createdAt: stamp)],
            policy: .standard, now: stamp, timeZone: utc)

        #expect(forwards == backwards)
        #expect(forwards.keptIDs == ["b"])
    }

    // MARK: - The policy itself

    @Test func negativeAndAbsurdCountsAreClamped() {
        #expect(SnapshotRetentionPolicy(dailyCount: -5, weeklyCount: -1) == .keepEverything)
        let huge = SnapshotRetentionPolicy(dailyCount: .max, weeklyCount: .max)
        #expect(huge.dailyCount == SnapshotRetentionPolicy.maximumCount)
        #expect(huge.weeklyCount == SnapshotRetentionPolicy.maximumCount)
    }

    /// A count out of range in a stored settings blob is clamped on the way in, and a missing field
    /// falls back to the shipped default rather than silently turning thinning off.
    @Test func aStoredPolicyIsClampedAndCompletedOnDecoding() throws {
        let decoder = JSONDecoder()
        let negative = try decoder.decode(
            SnapshotRetentionPolicy.self, from: Data(#"{"daily":-3,"weekly":9}"#.utf8))
        #expect(negative == SnapshotRetentionPolicy(dailyCount: 0, weeklyCount: 9))

        let empty = try decoder.decode(SnapshotRetentionPolicy.self, from: Data("{}".utf8))
        #expect(empty == .standard)

        let roundTripped = try decoder.decode(
            SnapshotRetentionPolicy.self, from: try JSONEncoder().encode(SnapshotRetentionPolicy.standard))
        #expect(roundTripped == .standard)
    }

    // MARK: - The configurable tail (GitHub #25)

    /// Six months of weekly snapshots, with both readings of "then keep forever" asked of the same
    /// timeline. The daily and weekly windows are deliberately narrow so almost everything falls
    /// into the tail, which is the part under test.
    private func tailTimeline() -> [(String, String)] {
        [
            ("jun-07", "2026-06-07 10:00"),
            ("jun-21", "2026-06-21 10:00"),
            ("jul-05", "2026-07-05 10:00"),
            ("jul-26", "2026-07-26 10:00"),
            ("aug-09", "2026-08-09 10:00"),
            ("sep-13", "2026-09-13 10:00"),
            ("dec-23", "2026-12-23 10:00"),
        ]
    }

    /// The default, and what already shipped: the tail is never touched.
    @Test func keepEverythingLeavesTheTailAlone() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates(tailTimeline(), in: utc),
            policy: SnapshotRetentionPolicy(dailyCount: 1, weeklyCount: 1, tail: .keepEverything),
            now: try instant("2026-12-23 18:00", in: utc),
            timeZone: utc)

        #expect(plan.dropped.isEmpty, "Nothing older than the windows may be dropped")
        #expect(plan.kept.count == 7)
    }

    /// The same timeline under monthly thinning: June had two snapshots and July had two, so one
    /// of each goes; the months with a single snapshot are untouched.
    @Test func monthlyThinsTheTailToOnePerCalendarMonth() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates(tailTimeline(), in: utc),
            policy: SnapshotRetentionPolicy(dailyCount: 1, weeklyCount: 1, tail: .monthly),
            now: try instant("2026-12-23 18:00", in: utc),
            timeZone: utc)
        let why = reasons(plan)

        // Newest of its month survives; the earlier one in the same month does not.
        #expect(why["jun-21"] == .newestOfItsMonth)
        #expect(why["jun-07"] == .supersededLaterThatMonth)
        #expect(why["jul-26"] == .newestOfItsMonth)
        #expect(why["jul-05"] == .supersededLaterThatMonth)
        #expect(why["aug-09"] == .newestOfItsMonth)
        #expect(why["sep-13"] == .newestOfItsMonth)
        #expect(plan.droppedIDs.sorted() == ["jul-05", "jun-07"])
    }

    /// The guarantee that has to survive every policy: the snapshot a panicking user reaches for
    /// first is never the one deleted.
    @Test func monthlyStillNeverDropsTheNewest() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates([
                ("older", "2026-12-23 09:00"),
                ("newest", "2026-12-23 19:00"),
            ], in: utc),
            policy: SnapshotRetentionPolicy(dailyCount: 0, weeklyCount: 0, tail: .monthly),
            now: try instant("2026-12-23 23:00", in: utc),
            timeZone: utc)
        let why = reasons(plan)

        #expect(why["newest"] == .newest)
        #expect(plan.droppedIDs == ["older"], "Same month, so the older one is thinned")
    }

    /// A month boundary is a month boundary, not thirty days: 31 January and 1 February are
    /// different buckets even though they are a day apart.
    @Test func adjacentDaysInDifferentMonthsAreDifferentBuckets() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates([
                ("jan-31", "2026-01-31 10:00"),
                ("feb-01", "2026-02-01 10:00"),
                ("now", "2026-12-23 10:00"),
            ], in: utc),
            policy: SnapshotRetentionPolicy(dailyCount: 1, weeklyCount: 1, tail: .monthly),
            now: try instant("2026-12-23 18:00", in: utc),
            timeZone: utc)

        #expect(plan.dropped.isEmpty, "Three snapshots in three distinct months")
    }

    /// February is 28 days and the day-stepping trick used for weeks would get this wrong, which
    /// is why the month boundary goes through `dateComponents`.
    @Test func aShortMonthIsStillOneBucket() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates([
                ("feb-01", "2026-02-01 10:00"),
                ("feb-28", "2026-02-28 10:00"),
                ("now", "2026-12-23 10:00"),
            ], in: utc),
            policy: SnapshotRetentionPolicy(dailyCount: 1, weeklyCount: 1, tail: .monthly),
            now: try instant("2026-12-23 18:00", in: utc),
            timeZone: utc)
        let why = reasons(plan)

        #expect(why["feb-28"] == .newestOfItsMonth)
        #expect(why["feb-01"] == .supersededLaterThatMonth)
    }

    /// The same injected-zone rule the days and weeks follow: where a month begins must not depend
    /// on the Mac that happens to be running the prune.
    @Test func theInjectedTimeZoneDecidesWhereAMonthBegins() throws {
        let plus13 = try #require(TimeZone(secondsFromGMT: 13 * 3600))
        // 23:30 on 31 July in UTC is already 12:30 on 1 August at +13.
        let entries = [("late-july", "2026-07-31 23:30"), ("mid-august", "2026-08-15 10:00")]

        let inUTC = SnapshotRetention.plan(
            for: try candidates(entries, in: utc),
            policy: SnapshotRetentionPolicy(dailyCount: 1, weeklyCount: 1, tail: .monthly),
            now: try instant("2026-12-23 18:00", in: utc),
            timeZone: utc)
        #expect(inUTC.dropped.isEmpty, "July and August are separate months in UTC")

        let shifted = SnapshotRetention.plan(
            for: try candidates(entries, in: utc),
            policy: SnapshotRetentionPolicy(dailyCount: 1, weeklyCount: 1, tail: .monthly),
            now: try instant("2026-12-23 18:00", in: utc),
            timeZone: plus13)
        #expect(
            shifted.droppedIDs == ["late-july"],
            "At +13 that snapshot lands in August, so August has two and is thinned")
    }

    /// Monthly thinning must never reach into the daily or weekly windows — those have their own
    /// rules and the tail begins where they end.
    @Test func monthlyDoesNotDisturbTheWindowsInFront() throws {
        let plan = SnapshotRetention.plan(
            for: try candidates([
                ("today-early", "2026-12-23 08:00"),
                ("today-late", "2026-12-23 20:00"),
                ("last-week", "2026-12-15 10:00"),
                ("long-ago-a", "2026-03-02 10:00"),
                ("long-ago-b", "2026-03-20 10:00"),
            ], in: utc),
            policy: SnapshotRetentionPolicy(dailyCount: 30, weeklyCount: 26, tail: .monthly),
            now: try instant("2026-12-23 22:00", in: utc),
            timeZone: utc)
        let why = reasons(plan)

        // Both of today's are inside the daily window, which collapses them by day as before.
        #expect(why["today-late"] == .newest)
        #expect(why["today-early"] == .supersededLaterThatDay)
        #expect(why["last-week"] == .newestOfItsDay)
        // Only the pair out in the tail is thinned by month.
        #expect(why["long-ago-b"] == .newestOfItsMonth)
        #expect(why["long-ago-a"] == .supersededLaterThatMonth)
    }

    /// The safety property behind the default. A blob from a build that did not know about the
    /// tail, or one naming a mode this build does not recognise, must not start deleting history.
    @Test func anUnknownOrAbsentTailNeverMeansMonthly() throws {
        let decoder = JSONDecoder()

        let old = try decoder.decode(
            SnapshotRetentionPolicy.self, from: Data(#"{"daily":30,"weekly":26}"#.utf8))
        #expect(old.tail == .keepEverything, "A blob with no tail keeps everything")

        let unknown = try decoder.decode(
            SnapshotRetentionPolicy.self,
            from: Data(#"{"daily":30,"weekly":26,"tail":"quarterly"}"#.utf8))
        #expect(unknown.tail == .keepEverything, "An unrecognised mode must not delete")

        #expect(SnapshotRetentionPolicy.standard.tail == .keepEverything)
        #expect(SnapshotRetentionPolicy(dailyCount: 1, weeklyCount: 1).tail == .keepEverything)
    }

    @Test func aTailChoiceRoundTripsThroughSettings() throws {
        let policy = SnapshotRetentionPolicy(dailyCount: 7, weeklyCount: 4, tail: .monthly)
        let data = try JSONEncoder().encode(policy)
        #expect(try JSONDecoder().decode(SnapshotRetentionPolicy.self, from: data) == policy)
    }
}
