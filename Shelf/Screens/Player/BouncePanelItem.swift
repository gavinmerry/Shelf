import Foundation
import ShelfCore

/// One bounce in the tab strip: `mix v4 · today`.
struct BouncePanelItem: Identifiable, Equatable, Sendable {
    let url: URL
    /// The file name without its extension, e.g. `mix v4`.
    let title: String
    /// When it was written: `today`, `yesterday`, `8 Nov`.
    let detail: String?

    var id: URL { url }

    init(url: URL, title: String? = nil, detail: String? = nil) {
        self.url = url
        self.title = title ?? BounceNaming.title(for: url)
        self.detail = detail
    }

    init(record: BounceRecord, now: Date = Date()) {
        let url = URL(fileURLWithPath: record.path)
        self.init(
            url: url,
            title: BounceNaming.title(for: url),
            detail: BounceNaming.day(Date(timeIntervalSince1970: record.mtime), now: now))
    }

    /// `mix v4 · today`.
    var label: String {
        ShelfFormat.joined([title, detail ?? ""])
    }

    /// Newest first, as the mockup's tab strip is ordered (DESIGN.md §3.2).
    static func items(from records: [BounceRecord], now: Date = Date()) -> [BouncePanelItem] {
        records
            .sorted { ($0.mtime, $0.path) > ($1.mtime, $1.path) }
            .map { BouncePanelItem(record: $0, now: now) }
    }
}

enum BounceNaming {
    /// The file name without its extension.
    static func title(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }

    /// `Night Bus Home – mix v4`, the player bar's title.
    static func playerTitle(project: String?, bounce: URL) -> String {
        let name = title(for: bounce)
        guard let project, !project.isEmpty else { return name }
        return "\(project) \(ShelfGlyph.enDash) \(name)"
    }

    /// `today`, `yesterday`, `8 Nov`, `14 Oct 2025`.
    static func day(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday"
        }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}
