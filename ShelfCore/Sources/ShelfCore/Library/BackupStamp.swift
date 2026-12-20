import Foundation

/// The `[YYYY-MM-DD HHMMSS]` timestamp Live puts in an auto-backup file name.
///
/// Held as calendar fields rather than a `Date` because Live writes wall-clock local time with no
/// zone, and ordering backups must not depend on which zone the Mac is in today.
public struct BackupStamp: Sendable, Hashable, Comparable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int
    public let hour: Int
    public let minute: Int
    public let second: Int

    public init(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
    }

    /// Parses exactly `YYYY-MM-DD HHMMSS`.
    public init?(_ text: String) {
        let chars = Array(text)
        guard chars.count == 17, chars[4] == "-", chars[7] == "-", chars[10] == " " else { return nil }

        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                let character = chars[index]
                guard character.isASCII, let digit = character.wholeNumberValue, digit < 10 else { return nil }
                value = value * 10 + digit
            }
            return value
        }

        guard let year = number(0..<4),
              let month = number(5..<7),
              let day = number(8..<10),
              let hour = number(11..<13),
              let minute = number(13..<15),
              let second = number(15..<17),
              (1...12).contains(month),
              (1...31).contains(day),
              hour < 24, minute < 60, second < 61
        else { return nil }

        self.init(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
    }

    public func date(in timeZone: TimeZone = .current) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second
        ))
    }

    public var description: String {
        func pad(_ value: Int, _ width: Int) -> String {
            let digits = String(value)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2)) \(pad(hour, 2))\(pad(minute, 2))\(pad(second, 2))"
    }

    public static func < (lhs: BackupStamp, rhs: BackupStamp) -> Bool {
        (lhs.year, lhs.month, lhs.day, lhs.hour, lhs.minute, lhs.second)
            < (rhs.year, rhs.month, rhs.day, rhs.hour, rhs.minute, rhs.second)
    }
}

/// Splits `post_ben_ufo [2026-10-26 210033].als` into the set's name at save time and the stamp.
///
/// The name is whatever the set was called then, and users rename sets, so it is never a key:
/// DESIGN.md 4.1 groups versions by project folder.
public enum BackupFileName {
    public static func parse(_ fileName: String) -> (setName: String, stamp: BackupStamp)? {
        var base = fileName
        if base.lowercased().hasSuffix("." + ProjectLayout.setFileExtension) {
            base = String(base.dropLast(ProjectLayout.setFileExtension.count + 1))
        }
        guard base.hasSuffix("]"), let open = base.lastIndex(of: "[") else { return nil }

        let inner = base[base.index(after: open)..<base.index(before: base.endIndex)]
        guard let stamp = BackupStamp(String(inner)) else { return nil }

        var name = String(base[base.startIndex..<open])
        if name.hasSuffix(" ") { name.removeLast() }
        guard !name.isEmpty else { return nil }
        return (name, stamp)
    }
}
