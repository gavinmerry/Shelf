import Foundation
import Testing

/// Locates the repository's read-only fixtures, and builds throwaway project trees in a temp
/// folder for the cases the fixture cannot cover.
enum LibraryFixtures {
    static let repositoryRoot: URL = {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fileManager = FileManager()
        while directory.path != "/" {
            let candidate = directory
                .appendingPathComponent("fixtures", isDirectory: true)
                .appendingPathComponent("Triple Point - UKG Idea 2", isDirectory: true)
            if fileManager.fileExists(atPath: candidate.path) { return directory }
            directory = directory.deletingLastPathComponent()
        }
        fatalError("Could not find the repository fixtures folder above \(#filePath)")
    }()

    static var fixturesRoot: URL {
        repositoryRoot.appendingPathComponent("fixtures", isDirectory: true)
    }

    static var triplePoint: URL {
        fixturesRoot.appendingPathComponent("Triple Point - UKG Idea 2", isDirectory: true)
    }

    /// The five Crop samples the current set references (fixtures/README.md).
    static let referencedCropSampleNames = [
        "NA_DP2SG_132_top_loop_tinz_and_needles_full [2026-12-18 125232].wav",
        "NA_DP2SG_132_top_loop_tinz_and_needles_full [2026-12-18 125736].wav",
        "NA_DP2SG_132_top_loop_tinz_and_needles_full [2026-12-18 125930].wav",
        "NA_DP2SG_132_top_loop_tinz_and_needles_full [2026-12-18 130106].wav",
        "NA_DP2SG_135_drum_loop_full_christen [2026-12-18 125041].wav",
    ]

    static var referencedCropSampleURLs: [URL] {
        let crop = triplePoint
            .appendingPathComponent("Samples", isDirectory: true)
            .appendingPathComponent("Processed", isDirectory: true)
            .appendingPathComponent("Crop", isDirectory: true)
        return referencedCropSampleNames.map { crop.appendingPathComponent($0) }
    }

    static let unusedStemSampleName =
        "RKU_RTJ5_70_songstarter_loop_tape_watch_me_vocal_top [2026-10-23 224128] (Vocals).wav"
}

/// A scratch tree that is removed when `body` returns. Nothing is ever written into `fixtures/`.
func withLibraryTemporaryFolder<T>(_ body: (LibraryTemporaryFolder) throws -> T) throws -> T {
    let folder = try LibraryTemporaryFolder()
    defer { folder.remove() }
    return try body(folder)
}

struct LibraryTemporaryFolder {
    let url: URL
    private let fileManager = FileManager()

    init() throws {
        url = FileManager().temporaryDirectory
            .appendingPathComponent("shelf-library-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager().createDirectory(at: url, withIntermediateDirectories: true)
    }

    func remove() {
        try? fileManager.removeItem(at: url)
    }

    @discardableResult
    func makeDirectory(_ relativePath: String) throws -> URL {
        let target = url.appendingPathComponent(relativePath, isDirectory: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    @discardableResult
    func makeFile(_ relativePath: String, contents: String = "x", modified: Date? = nil) throws -> URL {
        let target = url.appendingPathComponent(relativePath)
        try fileManager.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: target)
        if let modified {
            try fileManager.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
        }
        return target
    }
}
