import Foundation

/// What the window shows while a scan runs. A cold scan is 211 project folders and 593 sets, so
/// "it is working, here is how far" has to be visible without blocking anything.
struct ScanState: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case idle
        case scanning
        case parsing
        case saving
        case failed(String)
    }

    var phase: Phase = .idle
    var projectsFound = 0
    var setsParsed = 0
    var setsTotal = 0
    var currentName: String?
    var fractionComplete: Double?
    var startedAt: Date?
    /// A watcher-driven refresh of single projects: quieter than a full scan.
    var updatingProjectCount = 0

    var isRunning: Bool {
        switch phase {
        case .scanning, .parsing, .saving: true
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
        case let .failed(message):
            return message
        }
    }

    /// The set being read, when there is one worth naming.
    var detailText: String? {
        guard isRunning, let currentName, !currentName.isEmpty else { return nil }
        return currentName
    }

    mutating func apply(_ progress: LibraryIndexProgress) {
        switch progress.phase {
        case .scanning: phase = .scanning
        case .parsing: phase = .parsing
        case .saving: phase = .saving
        case .finished: phase = .idle
        }
        projectsFound = progress.projectsFound
        setsParsed = progress.setsParsed
        setsTotal = progress.setsTotal
        currentName = progress.currentName
        fractionComplete = progress.fractionComplete
    }

    mutating func begin() {
        phase = .scanning
        projectsFound = 0
        setsParsed = 0
        setsTotal = 0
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
