import Foundation

/// How much backup history a destination keeps: DESIGN.md §3.3's `daily 30 · weekly 26 · forever`.
///
/// The counts are **window widths, not quotas**: `dailyCount` is a number of calendar days and
/// `weeklyCount` a number of calendar weeks. Zero therefore means "that window has no width, so
/// nothing is thinned by it" — `daily 0 · weekly 0` keeps every snapshot rather than deleting
/// every snapshot. These numbers come out of a text field in Settings, and the only safe reading
/// of a zero somebody typed by accident is the one that deletes nothing (principle 3).
public struct SnapshotRetentionPolicy: Sendable, Equatable, Codable {
    /// Counts are clamped to this, so a stored or mistyped value can never overflow the calendar
    /// arithmetic in `SnapshotRetention`. 10,000 days is 27 years and 10,000 weeks is 191 — both
    /// far beyond any history a destination could hold, so the clamp is unreachable in practice.
    public static let maximumCount = 10_000

    /// Days, ending with the day that holds `now`, over which one snapshot per day is kept.
    public let dailyCount: Int
    /// Weeks, ending with the week before the daily window, over which one snapshot per week is kept.
    public let weeklyCount: Int

    /// What DESIGN.md §3.3 shows in the Backup rules panel.
    public static let standard = SnapshotRetentionPolicy(dailyCount: 30, weeklyCount: 26)
    /// Thinning turned off: every snapshot is kept. See the note on zero above.
    public static let keepEverything = SnapshotRetentionPolicy(dailyCount: 0, weeklyCount: 0)

    public init(dailyCount: Int, weeklyCount: Int) {
        self.dailyCount = SnapshotRetentionPolicy.clamp(dailyCount)
        self.weeklyCount = SnapshotRetentionPolicy.clamp(weeklyCount)
    }

    private static func clamp(_ value: Int) -> Int { min(max(0, value), maximumCount) }

    private enum CodingKeys: String, CodingKey {
        case dailyCount = "daily"
        case weeklyCount = "weekly"
    }

    /// Routed through `init(dailyCount:weeklyCount:)` so a hand-edited or out-of-range stored value
    /// is clamped on the way in, not trusted. A missing key falls back to `standard`: a settings
    /// blob that lost a field should behave like the shipped default, not silently stop thinning.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let daily = try container.decodeIfPresent(Int.self, forKey: .dailyCount)
        let weekly = try container.decodeIfPresent(Int.self, forKey: .weeklyCount)
        self.init(
            dailyCount: daily ?? SnapshotRetentionPolicy.standard.dailyCount,
            weeklyCount: weekly ?? SnapshotRetentionPolicy.standard.weeklyCount)
    }
}

/// Which snapshots a retention policy keeps, and why (DESIGN.md §5, §11; issue #25).
///
/// **The interpretation is the one settled in DESIGN.md §11 and is not re-opened here:** keep the
/// newest snapshot of each calendar day across the daily window, the newest of each calendar week
/// across the weekly window immediately before it, and then *everything older, untouched, for
/// ever*. "Keep forever" is read literally, so retention only ever drops snapshots thinned out of
/// those two windows — it never trims the tail, and ten snapshots from one day three years ago all
/// survive. (The alternative, one per calendar month for ever, is what most backup tools mean; if
/// that is ever adopted it is a third window added here, not a change to this rule.)
///
/// Three guarantees worth stating because the delete loop depends on them:
///
/// - **The most recent snapshot is never dropped**, whatever the policy says. A destination is
///   never left without the snapshot a panicking user would reach for first.
/// - **The windows are anchored on `now`, not on the newest snapshot.** A destination nobody has
///   backed up to for a year falls entirely into the keep-for-ever tail and is not retroactively
///   thinned. Keeping too much is the safe failure; deleting is not.
/// - **A zero count means that window has no width**, so nothing is thinned by it. See
///   `SnapshotRetentionPolicy`.
///
/// Pure: dates in, verdicts out. No `FileManager` and no database, so every boundary below is a
/// unit test rather than a drive full of snapshots you have to plug in. Deleting the dropped
/// manifests and sweeping the objects they orphaned belongs to the pruner (#25), which calls this.
public enum SnapshotRetention {
    /// One snapshot, reduced to the only two things retention cares about. The caller maps its
    /// rows (`SnapshotRecord.id`, `createdAt`) onto these; nothing here reads the `snapshot` table.
    public struct Candidate: Sendable, Equatable {
        public var id: String
        public var createdAt: Date

        public init(id: String, createdAt: Date) {
            self.id = id
            self.createdAt = createdAt
        }
    }

    /// Why one snapshot survived or didn't. Carried so the UI and the log can say "superseded by a
    /// later snapshot that day" rather than just deleting something the user remembers taking.
    public enum Reason: String, Sendable, Equatable, Codable {
        case newest
        case newestOfItsDay
        case newestOfItsWeek
        case olderThanTheWindows
        case supersededLaterThatDay
        case supersededLaterThatWeek

        public var keeps: Bool {
            switch self {
            case .newest, .newestOfItsDay, .newestOfItsWeek, .olderThanTheWindows:
                true
            case .supersededLaterThatDay, .supersededLaterThatWeek:
                false
            }
        }
    }

    public struct Decision: Sendable, Equatable {
        public var id: String
        public var createdAt: Date
        public var reason: Reason

        public var keeps: Bool { reason.keeps }

        public init(id: String, createdAt: Date, reason: Reason) {
            self.id = id
            self.createdAt = createdAt
            self.reason = reason
        }
    }

    /// Every candidate with its verdict, newest first.
    public struct Plan: Sendable, Equatable {
        public var decisions: [Decision]

        public init(decisions: [Decision]) {
            self.decisions = decisions
        }

        public var kept: [Decision] { decisions.filter(\.keeps) }
        public var dropped: [Decision] { decisions.filter { !$0.keeps } }
        public var keptIDs: [String] { kept.map(\.id) }
        public var droppedIDs: [String] { dropped.map(\.id) }
    }

    /// The plan for one project at one destination.
    ///
    /// `timeZone` decides where a day and a week begin, and is injected rather than taken from the
    /// machine: the same destination must thin the same way whichever Mac, and whichever locale,
    /// last opened it.
    public static func plan(
        for candidates: [Candidate],
        policy: SnapshotRetentionPolicy,
        now: Date,
        timeZone: TimeZone
    ) -> Plan {
        guard !candidates.isEmpty else { return Plan(decisions: []) }

        let calendar = calendar(in: timeZone)
        let today = calendar.startOfDay(for: now)

        // The daily window is the `dailyCount` days ending today. The weekly window is the
        // `weeklyCount` weeks ending with the week that holds the last day before it — so a week
        // straddling the start of the daily window still keeps its own newest snapshot, and the two
        // windows cover a continuous stretch of time. A nil boundary means "no window": either the
        // count is zero, or the calendar refused the arithmetic, and both fall through to keeping
        // everything.
        let dailyStart: Date? = policy.dailyCount > 0
            ? calendar.date(byAdding: .day, value: -(policy.dailyCount - 1), to: today)
            : nil
        let lastWeeklyDay = dailyStart.flatMap { calendar.date(byAdding: .day, value: -1, to: $0) } ?? today
        let weeklyStart: Date? = policy.weeklyCount > 0
            ? calendar.date(
                byAdding: .day,
                value: -7 * (policy.weeklyCount - 1),
                to: startOfWeek(containing: lastWeeklyDay, in: calendar))
            : nil

        var seenDays: Set<Date> = []
        var seenWeeks: Set<Date> = []
        var decisions: [Decision] = []
        decisions.reserveCapacity(candidates.count)

        for (index, candidate) in newestFirst(candidates).enumerated() {
            let dayStart = calendar.startOfDay(for: candidate.createdAt)
            var reason: Reason
            if let dailyStart, dayStart >= dailyStart {
                reason = seenDays.insert(dayStart).inserted ? .newestOfItsDay : .supersededLaterThatDay
            } else if let weeklyStart {
                let weekStart = startOfWeek(containing: dayStart, in: calendar)
                if weekStart >= weeklyStart {
                    reason = seenWeeks.insert(weekStart).inserted ? .newestOfItsWeek : .supersededLaterThatWeek
                } else {
                    reason = .olderThanTheWindows
                }
            } else {
                reason = .olderThanTheWindows
            }
            // The newest is always kept. It is already first in whichever bucket it lands in, so
            // this only relabels it — but the invariant is then true by construction rather than by
            // the bucketing being right.
            if index == 0 { reason = .newest }
            decisions.append(Decision(id: candidate.id, createdAt: candidate.createdAt, reason: reason))
        }
        return Plan(decisions: decisions)
    }

    /// Ties are broken by id, descending, so two snapshots written in the same second still produce
    /// one stable answer instead of depending on the order the rows came back in.
    static func newestFirst(_ candidates: [Candidate]) -> [Candidate] {
        candidates.sorted {
            $0.createdAt == $1.createdAt ? $0.id > $1.id : $0.createdAt > $1.createdAt
        }
    }

    /// A fixed Gregorian calendar in `timeZone` whose week starts on Monday, as ISO 8601 has it.
    ///
    /// Deliberately not `Calendar.current`: that carries the machine's locale, which decides both
    /// the time zone and the first weekday, and "one per week" would then mean a different set of
    /// snapshots on a Mac set to the United States than on one set to Germany.
    static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 2
        return calendar
    }

    /// Computed by stepping back whole days from the day's start rather than via `weekOfYear`, so
    /// the answer depends on nothing but `firstWeekday`, and a clock change in the middle of the
    /// week cannot move the boundary.
    static func startOfWeek(containing dayStart: Date, in calendar: Calendar) -> Date {
        let weekday = calendar.component(.weekday, from: dayStart)
        let offset = (weekday - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -offset, to: dayStart) ?? dayStart
    }
}
