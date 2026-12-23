import Foundation
import ShelfCore

/// A throwaway copy of the real fixture project, laid out the way the app runs: the project under a
/// library root, the database and the User Library somewhere else entirely (DESIGN.md principle 2).
///
/// Nothing is ever written into `fixtures/` (CLAUDE.md).
public struct SafetyProjectTree: Sendable {
    public let root: URL

    /// The folder handed to the indexer as a library root.
    public var libraryRoot: URL { root.appendingPathComponent("Library", isDirectory: true) }
    /// The project whose every byte must survive a scan.
    public var projectFolder: URL {
        libraryRoot.appendingPathComponent(Self.projectFolderName, isDirectory: true)
    }
    /// Stands in for `~/Music/Ableton/User Library`.
    public var userLibrary: URL { root.appendingPathComponent("User Library", isDirectory: true) }
    /// Stands in for `~/Library/Application Support/Shelf/`, deliberately outside `libraryRoot`.
    public var databaseURL: URL {
        root
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("library.db", isDirectory: false)
    }

    public static let projectFolderName = "Night Bus Home"
    public static let bounceFileName = "Night Bus Home (rough master).wav"

    /// Paths relative to `libraryRoot`, for assertions about what the fingerprint covers.
    public static func path(_ relativeToProject: String) -> String {
        "\(projectFolderName)/\(relativeToProject)"
    }

    public init() throws {
        let fileManager = FileManager()
        root = fileManager.temporaryDirectory
            .appendingPathComponent("shelf-safety-tests-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: userLibrary, withIntermediateDirectories: true)
        try fileManager.copyItem(at: ShelfFixtures.triplePoint, to: projectFolder)
        // Git cannot store the fixture's empty `Ableton Project Info/`, so the copy gets a real one
        // and the project is found by DESIGN.md 4.1's primary rule rather than its fallback.
        try fileManager.createDirectory(
            at: projectFolder.appendingPathComponent(
                ProjectLayout.projectInfoFolderName, isDirectory: true),
            withIntermediateDirectories: true)
        // The fixture ships no bounce, and a scan that finds nothing proves nothing.
        try fileManager.copyItem(
            at: ShelfFixtures.referencedCropSampleURLs[0],
            to: projectFolder.appendingPathComponent(Self.bounceFileName))
    }

    public func remove() {
        try? setWritable(true)
        try? FileManager().removeItem(at: root)
    }

    /// A gzip header and nothing after it: what Live leaves behind when a save is interrupted.
    @discardableResult
    public func addTruncatedBackup(named name: String) throws -> URL {
        let url = projectFolder
            .appendingPathComponent(ProjectLayout.backupFolderName, isDirectory: true)
            .appendingPathComponent(name)
        try Data([0x1F, 0x8B, 0x08, 0x00]).write(to: url)
        return url
    }

    /// Locks or unlocks the whole project folder, modelling finished work kept on a read-only or
    /// network volume. Directories keep `r-x`, so the tree can still be read and walked.
    public func setWritable(_ writable: Bool) throws {
        let fileManager = FileManager()
        var paths = [projectFolder.path]
        paths += try fileManager.subpathsOfDirectory(atPath: projectFolder.path)
            .map { projectFolder.appendingPathComponent($0).path }
        for path in paths {
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
            let mode: Int
            switch (isDirectory.boolValue, writable) {
            case (true, true): mode = 0o755
            case (true, false): mode = 0o555
            case (false, true): mode = 0o644
            case (false, false): mode = 0o444
            }
            try fileManager.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
        }
    }

    public func fingerprint() throws -> TreeFingerprint {
        try TreeFingerprint.read(libraryRoot)
    }

    public func indexer(database: ShelfDatabase) -> LibraryIndexer {
        var options = LibraryIndexer.Options()
        options.userLibraryRoot = userLibrary
        options.packRoots = []
        return LibraryIndexer(database: database, options: options, fileExistence: existenceChecker)
    }

    /// Reports a file as present only when it exists *and* sits inside this tree. Without it the
    /// fixture's absolute `/Users/...` sample paths resolve on the developer's Mac
    /// (fixtures/README.md).
    public var existenceChecker: RootScopedExistenceChecker {
        RootScopedExistenceChecker([root, root.resolvingSymlinksInPath()])
    }
}

public func withSafetyProjectTree<T>(
    _ body: @Sendable (SafetyProjectTree) async throws -> T
) async throws -> T {
    let tree = try SafetyProjectTree()
    defer { tree.remove() }
    return try await body(tree)
}

/// What a full pipeline run found, so a read-only assertion cannot pass by doing no work.
public struct PipelineOutcome: Sendable {
    public var summary: LibraryIndexer.Summary
    public var indexedProjectNames: [String]
    /// Every distinct tempo stored across all set rows: empty means nothing was really parsed.
    public var parsedTempos: [Double]
    public var bounceFileNames: [String]
    public var unusedSampleNames: [String]
}

/// Scan → parse → resolve → save over `tree`, then the two per-project scans the project page
/// runs: `BounceScanner` (DESIGN.md 4.9) and `UnusedSampleFinder` (DESIGN.md 4.10).
public func runPipeline(over tree: SafetyProjectTree) async throws -> PipelineOutcome {
    let database = try ShelfDatabase(fileURL: tree.databaseURL)
    let summary = try await tree.indexer(database: database).refresh(roots: [tree.libraryRoot])

    var names: [String] = []
    var tempos: Set<Double> = []
    for project in try await database.library.projects() {
        names.append(project.displayName)
        guard let projectID = project.id else { continue }
        for setFile in try await database.library.sets(projectID: projectID) {
            if let tempo = setFile.tempo { tempos.insert(tempo) }
        }
    }

    let bounces = try BounceScanner.bounces(inProjectFolder: tree.projectFolder)

    var unused: [String] = []
    for project in try ProjectScanner().scan(roots: [tree.libraryRoot]) {
        let provider = ALSSampleReferenceProvider(
            projectFolder: project.folder,
            userLibraryRoot: tree.userLibrary,
            packRoots: [],
            fileExistence: tree.existenceChecker)
        unused += try UnusedSampleFinder.unusedFiles(in: project, using: provider)
            .map(\.url.lastPathComponent)
    }

    return PipelineOutcome(
        summary: summary,
        indexedProjectNames: names.sorted(),
        parsedTempos: tempos.sorted(),
        bounceFileNames: bounces.map(\.fileName).sorted(),
        unusedSampleNames: unused.sorted())
}
