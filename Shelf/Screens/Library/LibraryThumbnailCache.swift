import Foundation
import Observation
import ShelfCore

/// What a Library row has to draw. There is no "measuring" case on purpose: a row never starts
/// an analysis, so a thumbnail is either stored or it is not.
enum LibraryThumbnail: Equatable, Sendable {
    case ready(WaveformEnvelope)
    /// Looked for, nothing stored yet. Drawn as nothing.
    case missing

    var envelope: WaveformEnvelope? {
        if case let .ready(envelope) = self { return envelope }
        return nil
    }
}

/// Where a row's thumbnail comes from. Injected so tests and previews never reach the disk.
protocol LibraryThumbnailSource: Sendable {
    /// nil when the project's newest bounce has no stored analysis, or it has no bounce at all.
    /// Called off the main actor.
    func thumbnail(projectID: Int64) async -> WaveformEnvelope?
}

/// Reads the peaks the analysis pipeline stored beside the database (DESIGN.md §2, §4.9).
///
/// It decodes no audio and starts no analysis. Measuring on demand is exactly what made pressing
/// play cost twenty seconds, and a table of 211 rows would pay it 211 times.
struct StoredPeaksThumbnailSource: LibraryThumbnailSource {
    let store: LibraryStore
    /// Enough detail for a 120pt thumbnail on a Retina display, and a sixteenth of what is on
    /// disk — a row holds about half a kilobyte rather than eight.
    var buckets: Int = 128

    func thumbnail(projectID: Int64) async -> WaveformEnvelope? {
        // The newest bounce, which is the one the row's play button plays.
        guard let bounce = try? await store.bounces(projectID: projectID).first,
              let bounceID = bounce.id,
              let peaks = try? await store.peaks(forBounceID: bounceID)
        else { return nil }
        return WaveformEnvelope(
            peaks: WaveformPeaksFile.downsample(peaks, toBuckets: buckets),
            duration: bounce.duration ?? 0)
    }
}

/// The Library table's thumbnails: loaded once per project, off the main actor, and only for the
/// rows that actually appear.
///
/// Rows that found nothing are re-checked on a backing-off timer, because the first import
/// analyses the whole library in the background and the thumbnails have to fill in behind it
/// without the user rescanning or relaunching.
@MainActor
@Observable
final class LibraryThumbnailCache {
    /// Bumped when entries that found nothing are dropped. A cell includes it in its task id, so
    /// bumping it is what makes the visible rows ask again.
    private(set) var generation: Int = 0

    @ObservationIgnored private var source: LibraryThumbnailSource?
    @ObservationIgnored private var entries: [Int64: LibraryThumbnail] = [:]
    @ObservationIgnored private var loads: [Int64: Task<LibraryThumbnail, Never>] = [:]
    @ObservationIgnored private var missing: Set<Int64> = []

    @ObservationIgnored private let baseInterval: Duration?
    @ObservationIgnored private var interval: Duration
    @ObservationIgnored private var recheck: Task<Void, Never>?

    /// `recheckInterval: nil` turns the re-checking off, for previews and for tests that drive
    /// the cache by hand.
    init(recheckInterval: Duration? = .seconds(3)) {
        baseInterval = recheckInterval
        interval = recheckInterval ?? .seconds(3)
    }

    /// The Library screen calls this once it has the database. Rows that asked before the source
    /// arrived are dropped rather than left reading "nothing stored" forever.
    func connect(to source: LibraryThumbnailSource) {
        let hadNoSource = self.source == nil
        self.source = source
        if hadNoSource, !missing.isEmpty { dropMissing() }
    }

    /// What is already known, without starting a load. A recycled cell reads this first so it
    /// does not show the previous row's waveform while the new one loads.
    func known(projectID: Int64) -> LibraryThumbnail? {
        entries[projectID]
    }

    /// A project with no bounce has nothing to show and nothing to wait for, so it never reaches
    /// the database and is never re-checked.
    func thumbnail(for row: LibraryRow) async -> LibraryThumbnail {
        guard row.bounceCount > 0 else {
            entries[row.id] = .missing
            missing.remove(row.id)
            return .missing
        }
        return await thumbnail(projectID: row.id)
    }

    /// Loads the project's thumbnail, sharing one load between rows that ask at the same time.
    func thumbnail(projectID: Int64) async -> LibraryThumbnail {
        if let entry = entries[projectID] {
            // Re-arms the timer after the screen was left and came back, so a library that is
            // still being analysed keeps filling in.
            if missing.contains(projectID) { scheduleRecheck() }
            return entry
        }
        if let running = loads[projectID] { return await running.value }
        guard let source else {
            // Asked before the screen handed the database over. Not an answer, so it is not
            // cached: the re-check picks it up as soon as `connect(to:)` lands.
            note(missing: projectID)
            return .missing
        }

        let load = Task<LibraryThumbnail, Never> {
            if let envelope = await source.thumbnail(projectID: projectID), !envelope.isEmpty {
                return .ready(envelope)
            }
            return .missing
        }
        loads[projectID] = load
        let entry = await load.value
        loads[projectID] = nil
        entries[projectID] = entry
        switch entry {
        case .ready:
            // Something is being analysed, so start the next re-check from the short interval.
            interval = baseInterval ?? interval
            missing.remove(projectID)
        case .missing:
            note(missing: projectID)
        }
        return entry
    }

    /// Stops the re-check while the Library is off screen. The loads in flight are left to finish
    /// and cache: they are two short reads each, and cancelling one would race a row that asked
    /// again on the way back in.
    func stopRechecking() {
        recheck?.cancel()
        recheck = nil
    }

    private func note(missing projectID: Int64) {
        missing.insert(projectID)
        scheduleRecheck()
    }

    private func scheduleRecheck() {
        guard baseInterval != nil, recheck == nil, !missing.isEmpty else { return }
        let delay = interval
        recheck = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.recheckFired(after: delay)
        }
    }

    private func recheckFired(after delay: Duration) {
        recheck = nil
        // Backs off so a library whose bounces will never analyse — an unreadable file, a format
        // nothing can decode — settles down instead of querying every three seconds forever.
        interval = min(.seconds(30), delay * 2)
        dropMissing()
    }

    private func dropMissing() {
        guard !missing.isEmpty else { return }
        for projectID in missing { entries[projectID] = nil }
        missing.removeAll()
        generation &+= 1
    }
}
