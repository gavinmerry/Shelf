import Foundation

/// The one-line "what changed" under each set version (DESIGN.md §4.5).
///
/// Consecutive versions are diffed on Live version, tempo, track count, scene count and the
/// plugin list — the facts Shelf actually stores. Anything it does not track is not claimed.
enum SetVersionSummary {
    /// How many plugin names a summary names before it starts counting.
    static let nameLimit = 3

    static func summary(for version: SetVersion, previous: SetVersion?) -> String? {
        guard let previous else { return nil }
        guard version.hasParsedFacts, previous.hasParsedFacts else { return nil }

        var parts: [String] = []
        parts.append(contentsOf: liveVersionChange(from: previous, to: version))
        parts.append(contentsOf: tempoChange(from: previous, to: version))
        parts.append(contentsOf: countChange(
            from: previous.trackCount, to: version.trackCount, singular: "track", plural: "tracks"))
        parts.append(contentsOf: countChange(
            from: previous.sceneCount, to: version.sceneCount, singular: "scene", plural: "scenes"))
        parts.append(contentsOf: pluginChange(from: previous, to: version))

        return parts.isEmpty ? nil : ShelfFormat.joined(parts)
    }

    private static func liveVersionChange(from previous: SetVersion, to version: SetVersion) -> [String] {
        guard let before = previous.shortLiveVersion, let after = version.shortLiveVersion,
              before != after
        else { return [] }
        return ["Live \(before) \(ShelfGlyph.arrowRight) \(after)"]
    }

    private static func tempoChange(from previous: SetVersion, to version: SetVersion) -> [String] {
        guard let before = previous.tempo, let after = version.tempo,
              abs(before - after) > 0.01
        else { return [] }
        return ["tempo \(ShelfFormat.bpm(before)) \(ShelfGlyph.arrowRight) \(ShelfFormat.bpm(after))"]
    }

    private static func countChange(
        from before: Int?, to after: Int?, singular: String, plural: String
    ) -> [String] {
        guard let before, let after, before != after else { return [] }
        return ["\(before) \(ShelfGlyph.arrowRight) \(after) \(after == 1 ? singular : plural)"]
    }

    private static func pluginChange(from previous: SetVersion, to version: SetVersion) -> [String] {
        let before = Set(previous.pluginNames.map { $0.lowercased() })
        let after = Set(version.pluginNames.map { $0.lowercased() })
        let added = version.pluginNames.filter { !before.contains($0.lowercased()) }
        let removed = previous.pluginNames.filter { !after.contains($0.lowercased()) }

        var parts: [String] = []
        if !added.isEmpty { parts.append("added \(list(added))") }
        if !removed.isEmpty { parts.append("removed \(list(removed))") }
        return parts
    }

    private static func list(_ names: [String]) -> String {
        guard names.count > nameLimit else { return names.joined(separator: ", ") }
        let shown = names.prefix(nameLimit).joined(separator: ", ")
        return "\(shown) and \(names.count - nameLimit) more"
    }
}
