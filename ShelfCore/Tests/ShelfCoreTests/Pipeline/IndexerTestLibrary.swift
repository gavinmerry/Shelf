import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

/// A throwaway library on disk shaped like the user's: several real projects copied from the
/// read-only fixture, one with `Backup/`, one pack-shaped folder, and one corrupt set.
///
/// Nothing is ever written into `fixtures/` (CLAUDE.md).
struct IndexerTestLibrary {
    let root: URL
    /// Stands in for `~/Music/Ableton/User Library`, so `RelativePathType` 6 refs resolve here or
    /// nowhere.
    let userLibrary: URL
    private let fileManager = FileManager()

    /// Fixture copies that keep their `Backup/` folder.
    static let projectsWithBackups = ["Triple Point - UKG Idea 2"]

    init() throws {
        root = FileManager().temporaryDirectory
            .appendingPathComponent("shelf-indexer-tests-\(UUID().uuidString)", isDirectory: true)
        userLibrary = root.appendingPathComponent("User Library", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: userLibrary, withIntermediateDirectories: true)
    }

    func remove() {
        try? fileManager.removeItem(at: root)
    }

    var projectsRoot: URL { root.appendingPathComponent("My Projects", isDirectory: true) }

    /// Reports a file as present only when it really exists *and* sits inside this throwaway
    /// library. Without it, the fixture's absolute `Path` values resolve on the developer's Mac and
    /// the five missing samples vanish (fixtures/README.md).
    var existenceChecker: RootScopedExistenceChecker {
        RootScopedExistenceChecker([root, root.resolvingSymlinksInPath()])
    }

    /// An indexer wired to this library: its User Library root, no pack roots, and the scoped
    /// existence check above.
    func indexer(
        _ database: ShelfDatabase,
        configure: (inout LibraryIndexer.Options) -> Void = { _ in }
    ) -> LibraryIndexer {
        var options = LibraryIndexer.Options()
        options.userLibraryRoot = userLibrary
        options.packRoots = []
        configure(&options)
        return LibraryIndexer(database: database, options: options, fileExistence: existenceChecker)
    }

    func project(_ name: String) -> URL {
        projectsRoot.appendingPathComponent(name, isDirectory: true)
    }

    /// Copies the fixture project under `My Projects/<name>`, optionally dropping `Backup/` so the
    /// library has projects with and without Live's auto-backups.
    @discardableResult
    func addFixtureProject(named name: String, keepingBackups: Bool = true) throws -> URL {
        let destination = project(name)
        try fileManager.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try fileManager.copyItem(at: ShelfFixtures.triplePoint, to: destination)

        // The copy carries the fixture's set name; rename it so each project has its own.
        let original = destination.appendingPathComponent("Triple Point - UKG Idea 2.als")
        let renamed = destination.appendingPathComponent("\(name).als")
        if original.path != renamed.path, fileManager.fileExists(atPath: original.path) {
            try fileManager.moveItem(at: original, to: renamed)
        }
        if !keepingBackups {
            try? fileManager.removeItem(at: destination.appendingPathComponent("Backup", isDirectory: true))
        }
        // Git cannot store the fixture's empty `Ableton Project Info/`, so the copies get a real
        // one and exercise the primary half of DESIGN.md 4.1.
        try fileManager.createDirectory(
            at: destination.appendingPathComponent(ProjectLayout.projectInfoFolderName, isDirectory: true),
            withIntermediateDirectories: true)
        return destination
    }

    /// A folder shaped exactly like `~/Music/Ableton/Factory Packs`: an `Ableton Project Info/`
    /// that would make it one giant project, an `Ableton Folder Info/` that says it is a pack, and
    /// nested project folders inside it.
    @discardableResult
    func addPackLibrary(named name: String = "Sound Pack") throws -> URL {
        let pack = root.appendingPathComponent(name, isDirectory: true)
        try fileManager.createDirectory(
            at: pack.appendingPathComponent(ProjectLayout.projectInfoFolderName, isDirectory: true),
            withIntermediateDirectories: true)
        try fileManager.createDirectory(
            at: pack.appendingPathComponent(ProjectLayout.packFolderInfoName, isDirectory: true),
            withIntermediateDirectories: true)
        try write("x", to: pack.appendingPathComponent("Pack Demo.als"))
        let nested = pack
            .appendingPathComponent("Lessons", isDirectory: true)
            .appendingPathComponent("Kit Project", isDirectory: true)
        try fileManager.createDirectory(
            at: nested.appendingPathComponent(ProjectLayout.projectInfoFolderName, isDirectory: true),
            withIntermediateDirectories: true)
        try write("x", to: nested.appendingPathComponent("Kit.als"))
        return pack
    }

    /// `Factory Packs` is pack content by name whatever it holds.
    @discardableResult
    func addFactoryPacks() throws -> URL {
        let packs = root.appendingPathComponent("Factory Packs", isDirectory: true)
        try fileManager.createDirectory(at: packs, withIntermediateDirectories: true)
        try write("x", to: packs.appendingPathComponent("Demo Set.als"))
        return packs
    }

    /// An audio file in the project folder, which is what DESIGN.md 4.9 counts as a bounce.
    ///
    /// The bytes are not audio. Nothing in `ShelfCore` decodes — that needs AVFoundation — so the
    /// test analyser reads the file's length and reports `bytes / 1000` seconds, which lets a test
    /// prove that the row holds *this* file's analysis rather than some other file's.
    @discardableResult
    func addBounce(
        toProjectNamed project: String,
        named name: String,
        seconds: Double
    ) throws -> URL {
        let url = self.project(project).appendingPathComponent(name, isDirectory: false)
        try write(String(repeating: "a", count: Int(seconds * 1_000)), to: url)
        return url
    }

    /// A project holding a `.als` that is not gzip at all. The real library has 593 sets and some
    /// of them will be odd.
    @discardableResult
    func addCorruptProject(named name: String = "Broken Project") throws -> URL {
        let folder = project(name)
        try fileManager.createDirectory(
            at: folder.appendingPathComponent(ProjectLayout.projectInfoFolderName, isDirectory: true),
            withIntermediateDirectories: true)
        try write("this is not a gzip stream", to: folder.appendingPathComponent("\(name).als"))
        return folder
    }

    /// A gzip header followed by nothing, which is what a half-written save looks like.
    @discardableResult
    func addTruncatedSet(inProjectNamed name: String = "Truncated Project") throws -> URL {
        let folder = project(name)
        try fileManager.createDirectory(
            at: folder.appendingPathComponent(ProjectLayout.projectInfoFolderName, isDirectory: true),
            withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(name).als")
        try Data([0x1F, 0x8B, 0x08, 0x00]).write(to: file)
        return file
    }

    func write(_ contents: String, to url: URL) throws {
        try fileManager.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    /// Makes one of the `RelativePathType` 6 refs resolve, so a test can prove the injected User
    /// Library root is really used.
    @discardableResult
    func addUserLibrarySample(relativePath: String) throws -> URL {
        let url = userLibrary.appendingPathComponent(relativePath)
        try write("not really audio", to: url)
        return url
    }

    func touch(_ url: URL, modified: Date) throws {
        try fileManager.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }
}

func withIndexerTestLibrary<T>(
    _ body: @Sendable (IndexerTestLibrary, ShelfDatabase) async throws -> T
) async throws -> T {
    let library = try IndexerTestLibrary()
    defer { library.remove() }
    let database = try ShelfDatabase(
        fileURL: library.root.appendingPathComponent("library.db", isDirectory: false))
    return try await body(library, database)
}

/// Collects progress reports from a run. The callback is `@Sendable` and fires from the indexer's
/// executor, so the reports need somewhere thread-safe to land.
final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [LibraryIndexer.Progress] = []

    var reports: [LibraryIndexer.Progress] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    var callback: @Sendable (LibraryIndexer.Progress) -> Void {
        { [self] report in
            lock.lock()
            storage.append(report)
            lock.unlock()
        }
    }

    func phases() -> [LibraryIndexer.Progress.Phase] {
        var seen: [LibraryIndexer.Progress.Phase] = []
        for report in reports where seen.last != report.phase {
            seen.append(report.phase)
        }
        return seen
    }
}
