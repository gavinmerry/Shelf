import Foundation
import ShelfCore

enum ALSFixtures {
    static let repositoryRoot: URL = {
        var url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
        while url.path != "/" {
            let marker = url.appendingPathComponent("fixtures/README.md")
            if FileManager.default.fileExists(atPath: marker.path) { return url }
            url = url.deletingLastPathComponent()
        }
        fatalError("Could not locate the repository root from \(#filePath)")
    }()

    static var projectFolder: URL {
        repositoryRoot.appendingPathComponent("fixtures/Triple Point - UKG Idea 2")
    }

    static var currentSet: URL {
        projectFolder.appendingPathComponent("Triple Point - UKG Idea 2.als")
    }

    /// The four Live auto-backups, oldest first.
    static let backupNames = [
        "post_ben_ufo [2026-10-26 210033].als",
        "post_ben_ufo [2026-12-18 130836].als",
        "post_ben_ufo [2026-12-19 193732].als",
        "post_ben_ufo [2026-12-19 193753].als",
    ]

    static func backup(_ name: String) -> URL {
        projectFolder.appendingPathComponent("Backup").appendingPathComponent(name)
    }

    /// Current set last, matching the version-history table in `fixtures/README.md`.
    static var allSetsOldestFirst: [URL] {
        backupNames.map(backup) + [currentSet]
    }

    static func parseCurrentSet() throws -> ALSDocument {
        try ALSParser.parse(fileURL: currentSet)
    }
}

/// Reports a file as present only when it exists *and* sits under one of the injected
/// roots. Without this, every absolute `Path` in the fixture resolves on the
/// developer's Mac and the expected missing samples vanish.
struct RootScopedExistenceChecker: FileExistenceChecking {
    let roots: [String]

    init(_ roots: [URL]) {
        self.roots = roots.map { $0.standardizedFileURL.path }
    }

    func fileExists(atPath path: String) -> Bool {
        let isUnderARoot = roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        guard isUnderARoot else { return false }
        return FileManager.default.fileExists(atPath: path)
    }
}

/// Existence driven entirely by an explicit set of paths.
struct StubExistenceChecker: FileExistenceChecking {
    let existing: Set<String>

    init(_ existing: some Sequence<String>) {
        self.existing = Set(existing)
    }

    func fileExists(atPath path: String) -> Bool { existing.contains(path) }
}

/// Everything exists. Models the trap the resolver tests exist to catch.
struct EverythingExistsChecker: FileExistenceChecking {
    func fileExists(atPath path: String) -> Bool { true }
}

func makeTemporaryDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("shelf-als-tests-\(label)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
