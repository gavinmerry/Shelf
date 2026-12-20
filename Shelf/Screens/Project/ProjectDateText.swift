import Foundation

/// Dates as the mockup writes them: `Today 08:41`, `Yesterday 14:02`, `3 Nov`, `14 Oct 2024`.
///
/// `Date.FormatStyle` rather than a shared `DateFormatter` so this is `Sendable`, and the
/// user's locale decides 12- or 24-hour time.
enum ProjectDateText {
    static func stamp(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let time = date.formatted(.dateTime.hour().minute())
        if calendar.isDateInToday(date) { return "Today \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// The same, lower-cased for the middle of a sentence: `last saved today 08:41`.
    static func sentenceStamp(_ date: Date, now: Date = Date()) -> String {
        let text = stamp(date, now: now)
        guard text.hasPrefix("Today") || text.hasPrefix("Yesterday") else { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }

    /// Just the day: the value side of the `Created` stat card.
    static func day(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// `27 days ago`.
    static func relative(_ date: Date, now: Date = Date()) -> String {
        date.formatted(.relative(presentation: .numeric, unitsStyle: .wide))
    }
}
