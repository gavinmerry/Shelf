import Foundation
import GRDB
import ShelfTestSupport
import Testing
@testable import ShelfCore

/// Scan performance at something like real-library scale, without needing anyone's music.
///
/// The acceptance numbers in DESIGN.md §10 — 22 projects, 371 sets, ~28s cold, 0.07s warm — come
/// from `RealLibraryMeasurement`, which only runs when `SHELF_REAL_LIBRARY` points at an Ableton
/// library. That is the right call (CI has no library), but it means a regression in scan cost or
/// in the warm-cache path is invisible until someone re-runs the opt-in suite by hand (GitHub #13).
///
/// This covers the half that does not need real music: that a few hundred projects scan at all,
/// and that the second pass re-parses **nothing**. The warm assertion is the valuable one — the
/// cache hit is what makes a real library usable, and it is a single `mtime` comparison away from
/// silently never hitting.
///
/// **Set-only projects.** Each generated project gets the fixture's current set and an
/// `Ableton Project Info/`, and none of its samples or backups. Copying the whole 7.8 MB fixture a
/// few hundred times would cost gigabytes of disk for no extra coverage: the scan cost being
/// measured is set parsing, and a missing sample is a resolved-to-nothing path either way.
@Suite("Synthetic library at scale")
struct SyntheticLibraryScaleTests {
    /// Enough to be a different order of magnitude from the other indexer tests while staying
    /// inside a few seconds and ~100 MB. `SHELF_SCALE_PROJECTS` raises it for a one-off run.
    static var projectCount: Int {
        guard let raw = ProcessInfo.processInfo.environment["SHELF_SCALE_PROJECTS"],
              let parsed = Int(raw), parsed > 0
        else { return 120 }
        return parsed
    }

    /// One project folder holding a renamed copy of the fixture's current set.
    private func addSetOnlyProject(named name: String, under projectsRoot: URL) throws {
        let fileManager = FileManager()
        let folder = projectsRoot.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try fileManager.createDirectory(
            at: folder.appendingPathComponent(
                ProjectLayout.projectInfoFolderName, isDirectory: true),
            withIntermediateDirectories: true)
        try fileManager.copyItem(
            at: ShelfFixtures.triplePoint
                .appendingPathComponent("Triple Point - UKG Idea 2.als"),
            to: folder.appendingPathComponent("\(name).als"))
    }

    @Test("A few hundred projects scan, and the second pass re-parses nothing")
    func aLargeLibraryScansAndThenHitsTheCache() async throws {
        let count = Self.projectCount
        let fileManager = FileManager()
        let root = fileManager.temporaryDirectory
            .appendingPathComponent("shelf-scale-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: root) }

        let projectsRoot = root.appendingPathComponent("My Projects", isDirectory: true)
        try fileManager.createDirectory(at: projectsRoot, withIntermediateDirectories: true)
        for index in 0..<count {
            // Zero-padded so the on-disk order is not the insertion order, which is one more way
            // the scan could accidentally depend on enumeration order.
            try addSetOnlyProject(named: String(format: "Project %04d", index), under: projectsRoot)
        }

        let database = try ShelfDatabase(
            fileURL: root.appendingPathComponent("library.db", isDirectory: false))
        // Deliberately gentler than the shipping default, which sizes itself to the machine.
        // `swift test` runs suites in parallel, and this one is by far the heaviest: left
        // unbounded it saturated the GCD pool for minutes on CI and starved
        // `DestinationProberTests`, whose probe then reported a false timeout after 278 seconds.
        // A scale test exists to show the scan completes and the cache hits, not to find out how
        // many cores the runner has, so it takes two and leaves the rest alone.
        var options = LibraryIndexer.Options()
        options.maxConcurrentParses = 2
        options.maxConcurrentAnalyses = 1
        let indexer = LibraryIndexer(database: database, options: options)

        let coldStart = DispatchTime.now().uptimeNanoseconds
        let cold = try await indexer.refresh(roots: [root])
        let coldSeconds = Double(DispatchTime.now().uptimeNanoseconds - coldStart) / 1_000_000_000

        #expect(cold.projectsIndexed == count, "Every generated project should be indexed")
        let projects = try await database.library.projects()
        #expect(projects.count == count)

        let parsed = try await database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM set_file WHERE track_count IS NOT NULL")
                ?? 0
        }
        #expect(parsed == count, "Every set should have parsed, not just been listed")

        let warmStart = DispatchTime.now().uptimeNanoseconds
        let warm = try await indexer.refresh(roots: [root])
        let warmSeconds = Double(DispatchTime.now().uptimeNanoseconds - warmStart) / 1_000_000_000

        // The assertion that matters: nothing changed on disk, so nothing should be re-parsed and
        // every set should have come back off the cache instead.
        #expect(
            warm.setsParsed == 0,
            "A warm scan re-parsed \(warm.setsParsed) of \(count) sets; the cache is not hitting")
        #expect(
            warm.setsFromCache == count,
            "A warm scan served \(warm.setsFromCache) of \(count) sets from cache")
        #expect(
            try await database.library.projects().count == count,
            "A warm scan should not duplicate or drop projects")

        print("""
            [shelf] SCALE \(count) set-only projects — \
            cold \(String(format: "%.2f", coldSeconds))s, \
            warm \(String(format: "%.2f", warmSeconds))s, \
            warm re-parsed \(warm.setsParsed)
            """)
    }
}
