import Foundation

/// What the window shows while a scan runs. A cold scan is 211 project folders and 593 sets, so
/// "it is working, here is how far" has to be visible without blocking anything.
struct ScanState: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case idle
        case scanning
        case parsing
        case saving
        case analysingBounces
        case failed(String)
    }

    var phase: Phase = .idle
    var projectsFound = 0
    var setsParsed = 0
    var setsTotal = 0
    var bouncesAnalysed = 0
    var bouncesTotal = 0
    var currentName: String?
    var fractionComplete: Double?
    var startedAt: Date?
    /// A watcher-driven refresh of single projects: quieter than a full scan.
    var updatingProjectCount = 0

    var isRunning: Bool {
        switch phase {
        case .scanning, .parsing, .saving, .analysingBounces: true
        case .idle, .failed: false
        }
    }

    var isBusy: Bool { isRunning || updatingProjectCount > 0 }

    var failureMessage: String? {
        if case let .failed(message) = phase { return message }
        return nil
    }

    /// One line for the toolbar and the menu bar.
    var statusText: String {
        switch phase {
        case .idle:
            return updatingProjectCount > 0 ? "Updating\(ShelfGlyph.ellipsis)" : ""
        case .scanning:
            return projectsFound > 0
                ? "Looking for projects\(ShelfGlyph.ellipsis) \(ShelfFormat.count(projectsFound)) found"
                : "Looking for projects\(ShelfGlyph.ellipsis)"
        case .parsing:
            return setsTotal > 0
                ? "Reading sets\(ShelfGlyph.ellipsis) \(ShelfFormat.count(setsParsed)) of \(ShelfFormat.count(setsTotal))"
                : "Reading sets\(ShelfGlyph.ellipsis)"
        case .saving:
            return "Saving\(ShelfGlyph.ellipsis)"
        case .analysingBounces:
            return bouncesTotal > 0
                ? "Measuring bounces\(ShelfGlyph.ellipsis) \(ShelfFormat.count(bouncesAnalysed)) of \(ShelfFormat.count(bouncesTotal))"
                : "Measuring bounces\(ShelfGlyph.ellipsis)"
        case let .failed(message):
            return message
        }
    }

    /// The set being read, when there is one worth naming.
    var detailText: String? {
        guard isRunning, let currentName, !currentName.isEmpty else { return nil }
        return currentName
    }

    /// A bar alone does not read as moving during a first import of 54 bounces, so the number
    /// is shown next to it.
    var percentText: String? {
        guard isRunning, let fractionComplete else { return nil }
        return fractionComplete.formatted(.percent.precision(.fractionLength(0)))
    }

    mutating func apply(_ progress: LibraryIndexProgress) {
        switch progress.phase {
        case .scanning: phase = .scanning
        case .parsing: phase = .parsing
        case .saving: phase = .saving
        case .analysingBounces: phase = .analysingBounces
        case .finished: phase = .idle
        }
        projectsFound = progress.projectsFound
        setsParsed = progress.setsParsed
        setsTotal = progress.setsTotal
        bouncesAnalysed = progress.bouncesAnalysed
        bouncesTotal = progress.bouncesTotal
        currentName = progress.currentName
        fractionComplete = progress.fractionComplete ?? Self.bounceFraction(progress)
    }

    /// The analysis pass counts its files before it starts, so it always has a real percentage
    /// even when the indexer leaves `fractionComplete` nil.
    private static func bounceFraction(_ progress: LibraryIndexProgress) -> Double? {
        guard progress.phase == .analysingBounces, progress.bouncesTotal > 0 else { return nil }
        return min(1, Double(progress.bouncesAnalysed) / Double(progress.bouncesTotal))
    }

    mutating func begin() {
        phase = .scanning
        projectsFound = 0
        setsParsed = 0
        setsTotal = 0
        bouncesAnalysed = 0
        bouncesTotal = 0
        currentName = nil
        fractionComplete = nil
        startedAt = Date()
    }

    mutating func finish(error: String? = nil) {
        phase = error.map { Phase.failed($0) } ?? .idle
        currentName = nil
        fractionComplete = nil
        startedAt = nil
    }
}
