import Foundation
import GRDB
import Testing
@testable import ShelfCore

/// A read-only measurement of a real Ableton library, for the acceptance numbers in DESIGN.md 10.
///
/// Off unless `SHELF_REAL_LIBRARY` names a folder, because it depends on whatever is on the
/// machine running it. It writes a database into a temp folder and never touches the library:
///
///     SHELF_REAL_LIBRARY=~/Music/Ableton swift test --filter "Real library"
@Suite("Real library measurement")
struct RealLibraryMeasurement {
    static var root: URL? {
        guard let path = ProcessInfo.processInfo.environment["SHELF_REAL_LIBRARY"], !path.isEmpty
        else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    @Test("Cold then warm", .enabled(if: RealLibraryMeasurement.root != nil))
    func coldThenWarm() async throws {
        let root = try #require(Self.root)
        let directory = FileManager().temporaryDirectory
            .appendingPathComponent("shelf-real-measurement-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager().removeItem(at: directory) }
        let database = try ShelfDatabase(fileURL: directory.appendingPathComponent("library.db"))
        let indexer = LibraryIndexer(database: database)

        let cadence = ProgressCadence()
        let cold = try await indexer.refresh(roots: [root]) { _ in cadence.tick() }
        report("COLD", root: root, summary: cold)
        print("""
            [shelf] COLD progress updates: \(cadence.updates), \
            longest gap: \(String(format: "%.2f", cadence.longestGap))s
            """)

        let warm = try await indexer.refresh(roots: [root])
        report("WARM", root: root, summary: warm)

        let projects = try await database.library.projects()
        let sets = try await database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM set_file") ?? 0
        }
        let samples = try await database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sample_ref") ?? 0
        }
        let plugins = try await database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM plugin_use") ?? 0
        }
        let unparsed = try await database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM set_file WHERE track_count IS NULL") ?? 0
        }
        let bounces = try await database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM bounce") ?? 0
        }
        let analysedBounces = try await database.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM bounce WHERE hash IS NOT NULL AND peaks_path IS NOT NULL")
                ?? 0
        }
        print("""
            [shelf] ROWS project=\(projects.count) set_file=\(sets) (unparsed \(unparsed)) \
            sample_ref=\(samples) plugin_use=\(plugins) \
            bounce=\(bounces) (analysed \(analysedBounces))
            """)
        for failure in cold.failures.prefix(20) {
            print("[shelf] FAILURE \(failure.path): \(failure.reason)")
        }
        // Every one of these must be a genuinely absent file: the no-false-positives bar in DESIGN.md 10.
        let missing: [String] = try await database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT s.path, s.relative_path, s.relative_path_type,
                       (p.current_set_id IS NOT NULL) AS is_backup, COUNT(*) AS n
                FROM sample_ref s
                JOIN project p ON p.current_set_id = s.set_id
                WHERE s.status = 'missing'
                GROUP BY s.path, s.relative_path, s.relative_path_type
                ORDER BY s.path
                """).map { row in
                let path: String? = row["path"]
                let relative: String? = row["relative_path"]
                let type: Int? = row["relative_path_type"]
                let isBackup: Bool = row["is_backup"] ?? false
                let n: Int = row["n"] ?? 0
                let shown = (path?.isEmpty == false ? path : nil)
                    ?? (relative?.isEmpty == false ? "REL:\(relative!)" : nil)
                    ?? "<EMPTY PATH AND EMPTY RELATIVE PATH>"
                return "\(isBackup ? "backup " : "current")  type=\(type.map(String.init) ?? "nil")  x\(n)  \(shown)"
            }
        }
        print("[shelf] MISSING-ROWS total distinct groups: \(missing.count)")
        for line in missing { print("[shelf] MISSING \(line)") }

        #expect(warm.setsParsed == 0, "a warm run must re-parse nothing")
        #expect(warm.setsFromCache == cold.setsParsed - cold.failures.count)
    }

    private func report(_ label: String, root: URL, summary: LibraryIndexer.Summary) {
        print("""
            [shelf] \(label) \(root.path): projects=\(summary.projectsIndexed) \
            parsed=\(summary.setsParsed) cached=\(summary.setsFromCache) \
            failures=\(summary.failures.count) \
            bouncesAnalysed=\(summary.bouncesAnalysed) \
            bouncesSkipped=\(summary.bouncesSkipped) \
            bouncesFailed=\(summary.bouncesFailed) \
            projectsWithMissingSamples=\(summary.projectsWithMissingSamples) \
            missingSamples=\(summary.missingSampleCount) \
            duration=\(String(format: "%.2f", summary.duration))s
            """)
    }
}

/// How often the indexer reports, which is what decides whether a cold scan looks hung.
final class ProgressCadence: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var gap: TimeInterval = 0
    private var previous = Date()

    var updates: Int {
        lock.lock(); defer { lock.unlock() }
        return count
    }

    var longestGap: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return gap
    }

    func tick() {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        let now = Date()
        gap = max(gap, now.timeIntervalSince(previous))
        previous = now
    }
}
