import Foundation
import ShelfCore
import SwiftUI

/// One row of the Library table.
///
/// The derived values are stored rather than computed so `Table` can sort on them with
/// `KeyPathComparator`, and so the sort does not re-decode `parsed_json` per comparison.
struct LibraryRow: Identifiable {
    let id: Int64
    let summary: LibraryStore.ProjectSummary

    let name: String
    let folderPath: String
    let status: ProjectStatus
    let rating: Int?
    let tags: [String]
    let lastModified: Date?

    let setCount: Int
    let trackCount: Int?
    let pluginCount: Int
    let bounceCount: Int
    let missingSampleCount: Int
    let isArchived: Bool

    let tempo: Double?
    let keyName: String?
    /// nil when the set has no arrangement at all, which is not the same as zero (DESIGN.md §4.6).
    let lengthSeconds: Double?
    let isSessionIdea: Bool
    let sceneCount: Int?

    init?(_ summary: LibraryStore.ProjectSummary) {
        guard let id = summary.project.id else { return nil }
        self.id = id
        self.summary = summary

        let project = summary.project
        name = project.displayName
        folderPath = project.folderPath
        status = project.status
        rating = project.rating
        tags = summary.tags
        lastModified = project.lastModified
        isArchived = project.archived

        setCount = summary.setCount
        pluginCount = summary.pluginCount
        bounceCount = summary.bounceCount
        missingSampleCount = summary.missingSampleCount

        let set = summary.currentSet
        let details = set?.parsedDetails
        trackCount = set?.trackCount
        tempo = set?.tempo
        keyName = details?.keyName
        sceneCount = set?.sceneCount
        isSessionIdea = set?.isSessionIdea ?? false
        lengthSeconds = details?.arrangementLengthSeconds
    }

    // MARK: - Presentation

    /// `v4 · 27 tracks · 9 plugins`
    var metaLine: String {
        var parts = ["v\(setCount)"]
        if let trackCount {
            parts.append(trackCount == 1 ? "1 track" : "\(trackCount) tracks")
        }
        parts.append(pluginCount == 1 ? "1 plugin" : "\(pluginCount) plugins")
        return ShelfFormat.joined(parts)
    }

    var bpmText: String { tempo.map(ShelfFormat.bpm) ?? ShelfGlyph.emDash }

    var keyText: String {
        guard let keyName, !keyName.isEmpty else { return ShelfGlyph.emDash }
        return keyName
    }

    /// `Session idea · 8 scenes`, a duration, or an em dash when the set has no arrangement.
    var lengthText: String {
        if isSessionIdea, let sceneCount {
            return "Session idea\(ShelfGlyph.separator)\(sceneCount == 1 ? "1 scene" : "\(sceneCount) scenes")"
        }
        guard let lengthSeconds, lengthSeconds > 0 else { return ShelfGlyph.emDash }
        return ShelfFormat.duration(lengthSeconds)
    }

    /// Sorts session ideas after every real length rather than mixing them in at zero.
    var lengthSortKey: Double {
        if let lengthSeconds, lengthSeconds > 0, !isSessionIdea { return lengthSeconds }
        return .greatestFiniteMagnitude
    }

    var samplesHealth: ShelfHealth {
        if isArchived { return .inArchiveZip }
        if missingSampleCount > 0 { return .missingSamples(missingSampleCount) }
        return .allSamplesFound(nil)
    }

    var folderURL: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }

    var currentSetURL: URL? {
        summary.currentSet.map { URL(fileURLWithPath: $0.path) }
    }

    var shelfStatus: ShelfStatus { ShelfStatus(storedValue: status.rawValue) ?? .idea }
}

extension ProjectStatus {
    /// Sidebar and table ordering: the lifecycle order, not alphabetical.
    var sortIndex: Int {
        switch self {
        case .idea: 0
        case .inProgress: 1
        case .mixing: 2
        case .finished: 3
        case .archived: 4
        }
    }
}
