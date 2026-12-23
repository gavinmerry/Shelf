import Foundation
import ShelfCore
import ShelfTestSupport

/// The `.als` files inside the fixture project. The folder itself is located by `ShelfFixtures`,
/// which both test targets share (GitHub #39).
enum ALSFixtures {
    static var projectFolder: URL { ShelfFixtures.triplePoint }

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

func makeTemporaryDirectory(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("shelf-als-tests-\(label)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
