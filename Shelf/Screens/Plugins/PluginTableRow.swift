import Foundation
import ShelfCore
import SwiftUI

/// One row of the Plugins table.
///
/// Presentation is derived once, on the way in, so `Table` can sort on stored values and the
/// body of a 400-row table never formats a date or joins a format list again.
struct PluginTableRow: Identifiable {
    let id: String
    let plugin: PluginRow

    let name: String
    let nameSort: String
    /// "Instrument" or "Effect". Nil when nothing in the data says which, which is common.
    let kindLabel: String?
    let maker: String
    let makerSort: String
    let hasMaker: Bool
    let formats: String
    let formatsSort: String
    let projectCount: Int
    let lastUsedText: String
    let lastUsedSort: Date
    let status: PluginStatus
    let statusSort: Int
    let health: ShelfHealth?
    /// 0…1 against the busiest plugin in the same filter, so the bar means something.
    let usageFraction: Double

    init(_ plugin: PluginRow, busiest: Int, now: Date = Date()) {
        id = plugin.id
        self.plugin = plugin

        name = plugin.name.isEmpty ? ShelfGlyph.emDash : plugin.name
        nameSort = name.lowercased()
        kindLabel = plugin.kind.displayName

        let trimmedMaker = plugin.maker?.trimmingCharacters(in: .whitespacesAndNewlines)
        hasMaker = !(trimmedMaker ?? "").isEmpty
        maker = hasMaker ? (trimmedMaker ?? "") : ShelfGlyph.emDash
        makerSort = hasMaker ? maker.lowercased() : "\u{FFFF}"

        formats = plugin.formatsDisplay
        formatsSort = plugin.installedFormats.isEmpty ? "\u{FFFF}" : formats

        projectCount = plugin.projectCount
        lastUsedText = plugin.lastUsed.map { PluginDateText.lastUsed($0, now: now) } ?? ShelfGlyph.emDash
        lastUsedSort = plugin.lastUsed ?? .distantPast

        status = plugin.status
        statusSort = PluginTableRow.sortIndex(for: plugin.status)
        health = PluginTableRow.health(for: plugin.status)

        usageFraction = busiest > 0 ? min(1, Double(plugin.projectCount) / Double(busiest)) : 0
    }

    /// `.unknown` shows no badge at all: the matcher refused to decide, and a pill reading
    /// "Not sure" would look like a verdict (DESIGN.md §4.7).
    static func health(for status: PluginStatus) -> ShelfHealth? {
        switch status {
        case .installed: .installed
        case .missing: .notInstalled
        case .olderVersion: .olderVersion
        case .unknown: nil
        }
    }

    /// Worst first, so sorting by status surfaces the problems.
    static func sortIndex(for status: PluginStatus) -> Int {
        switch status {
        case .missing: 0
        case .olderVersion: 1
        case .unknown: 2
        case .installed: 3
        }
    }

    var statusHelp: String? {
        switch status {
        case .unknown:
            "Shelf could not identify this device well enough to say whether it is installed."
        case .olderVersion:
            plugin.note
        case .missing:
            "No plugin of this name is installed on this Mac."
        case .installed:
            nil
        }
    }
}

enum PluginDateText {
    /// "2 h ago", "Yesterday", "Tue", "3 Nov", "3 Nov 2024" — the mockup's ladder, and the
    /// one column on this screen that is prose rather than a measured value.
    static func lastUsed(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if calendar.isDateInToday(date) { return "\(Int(seconds / 3600)) h ago" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if seconds < 7 * 24 * 3600 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// "today 08:50", "3 Nov 08:50" — the subtitle's "Last checked …".
    static func lastChecked(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return "today \(time)" }
        if calendar.isDateInYesterday(date) { return "yesterday \(time)" }
        return "\(date.formatted(.dateTime.day().month(.abbreviated))) \(time)"
    }
}

extension PluginLibrarySummary {
    /// Rows for one filter, narrowed by the window's search field and scaled for the usage bar.
    func tableRows(filter: PluginRowFilter, search: String, now: Date = Date()) -> [PluginTableRow] {
        var matching = rows(matching: filter)
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            matching = matching.filter {
                $0.name.lowercased().contains(needle)
                    || ($0.maker?.lowercased().contains(needle) ?? false)
            }
        }
        let busiest = matching.map(\.projectCount).max() ?? 0
        return matching.map { PluginTableRow($0, busiest: busiest, now: now) }
    }
}
