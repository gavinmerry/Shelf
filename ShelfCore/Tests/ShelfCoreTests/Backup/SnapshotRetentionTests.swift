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
}
