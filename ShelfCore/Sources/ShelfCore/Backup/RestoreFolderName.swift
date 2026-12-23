import Foundation

/// Names the folder a restore writes into: `Night Bus Home (restored 2 Nov)` (DESIGN.md §5,
/// principle 3).
///
/// The name is the user-visible half of "nothing is overwritten", so the decisions behind it are
/// fixed here rather than at each call site:
///
/// - **The date is the day of the restore, not the day of the snapshot** (the open question in
///   GitHub #28). The word in the name is "restored", and what the folder has to answer, months
///   later, is "what is this sitting next to my project and when did it appear". Which snapshot it
///   came from is in the restore report and in the database, where it can be said exactly — "from
///   the backup of 2 Nov 14:12" — instead of being squeezed into a folder name that would read as
///   a date the folder was not created on.
/// - **Formatted by hand, never by `DateFormatter`.** A formatter follows the Mac's locale, so the
///   same restore would be `2 Nov`, `2 nov.`, `11月2日` or `٢ نوفمبر` depending on who ran it, and
///   this string becomes a path: something Shelf has to create, match and explain. The month table
///   below is English and hardcoded.
/// - **A `TimeZone` is injected; the calendar is not.** The zone genuinely varies — it decides
///   which day an instant near midnight falls on, and the user means their own day. A calendar does
///   not: an injected non-Gregorian one would hand back a different day *and* a month number this
///   table cannot name, so "stable across locales" would be a promise the signature quietly broke.
public enum RestoreFolderName {
    /// English, three letters, matching DESIGN.md §5's `(restored 2 Nov)`.
    public static let monthAbbreviations = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    /// Used when a manifest's display name sanitises away to nothing. A folder has to be called
    /// something, and an unnamed restore is still worth having.
    public static let fallbackDisplayName = "Restored project"

    /// APFS and HFS+ both cap one path component at 255 bytes. A name over the cap is not a
    /// cosmetic problem: `createDirectory` fails, and the restore would be reported as "the name is
    /// taken" when nothing of the sort is true.
    public static let maximumNameBytes = 255

    /// `Night Bus Home (restored 2 Nov)`, or `Night Bus Home (restored 2 Nov) 2` for the second
    /// restore of the same project on the same day.
    ///
    /// The counter sits *outside* the parenthetical so the parenthetical keeps one shape — a reader
    /// (and a future parser) sees `(restored <day> <month>)` whether it is the first restore or the
    /// fourth, and the names sort next to each other in Finder. Nothing here asks whether the name
    /// is free: `RestoreRunner` learns that from `createDirectory` failing, which is the only
    /// answer that cannot be stale by the time it is used.
    public static func make(
        displayName: String,
        restoredOn date: Date,
        timeZone: TimeZone,
        attempt: Int = 1
    ) -> String {
        let suffix = suffix(restoredOn: date, timeZone: timeZone, attempt: attempt)
        let room = maximumNameBytes - suffix.utf8.count
        return sanitised(displayName, toUTF8Bytes: room) + suffix
    }

    /// ` (restored 2 Nov)`, with the leading space, so the caller can measure what is left for the
    /// project's own name.
    static func suffix(restoredOn date: Date, timeZone: TimeZone, attempt: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.day, .month], from: date)
        let day = parts.day ?? 1
        let month = monthAbbreviations[min(max((parts.month ?? 1) - 1, 0), 11)]
        let base = " (restored \(day) \(month))"
        return attempt > 1 ? "\(base) \(attempt)" : base
    }

    /// A display name turned into something that is one path component and only one.
    ///
    /// The name comes out of a manifest, which came off disk, so it gets the same suspicion as the
    /// entry paths in `RestoreRelativePath`: a name of `../../Library` would otherwise put the
    /// restore somewhere the user never pointed at. `/` and `:` become `-` rather than being
    /// dropped, so `Night/Bus` stays legible instead of silently becoming `NightBus`; `:` is in
    /// that list because Finder still shows it as `/`.
    ///
    /// Leading dots go too. A restored project the user cannot see in Finder is indistinguishable
    /// from a restore that did not happen.
    static func sanitised(_ displayName: String, toUTF8Bytes limit: Int) -> String {
        var cleaned = String.UnicodeScalarView()
        for scalar in displayName.precomposedStringWithCanonicalMapping.unicodeScalars {
            switch scalar {
            case "/", ":":
                cleaned.append("-")
            default:
                // NUL truncates a C string on the way to the file system; the other controls are
                // nothing a user typed on purpose.
                if scalar.value < 0x20 || scalar.value == 0x7F { continue }
                cleaned.append(scalar)
            }
        }

        var name = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = fallbackDisplayName }

        if name.utf8.count > limit {
            var truncated = ""
            var used = 0
            for character in name {
                let width = String(character).utf8.count
                if used + width > limit { break }
                truncated.append(character)
                used += width
            }
            // Whole characters only, so a truncated name can never be half a multi-byte scalar.
            name = truncated.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = fallbackDisplayName }
        }
        return name
    }
}
