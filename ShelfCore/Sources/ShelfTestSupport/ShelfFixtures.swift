import Foundation

/// Locates the repository's read-only fixtures.
///
/// Shared by `ShelfCoreTests` and `ShelfPlatformTests`: both need the same project folder, and an
/// archive run that starts in one target and finishes in the other cannot have two ideas of where
/// the fixture is (GitHub #39).
public enum ShelfFixtures {
    /// Walked upwards from this file rather than taken from the working directory, which differs
    /// between `swift test` and an Xcode test run.
    public static let repositoryRoot: URL = {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fileManager = FileManager()
        while directory.path != "/" {
            let candidate = directory
                .appendingPathComponent("fixtures", isDirectory: true)
                .appendingPathComponent(projectFolderName, isDirectory: true)
            if fileManager.fileExists(atPath: candidate.path) { return directory }
            directory = directory.deletingLastPathComponent()
        }
        fatalError("Could not find the repository fixtures folder above \(#filePath)")
    }()

    public static let projectFolderName = "Triple Point - UKG Idea 2"

    /// `SHELF_FIXTURES` lets the same tests run from a copy of the sources outside the repository.
    public static var fixturesRoot: URL {
        if let override = ProcessInfo.processInfo.environment["SHELF_FIXTURES"] {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return repositoryRoot.appendingPathComponent("fixtures", isDirectory: true)
    }

    /// Read-only. CLAUDE.md: never modify a fixture; copy it somewhere writable first.
    public static var triplePoint: URL {
        fixturesRoot.appendingPathComponent(projectFolderName, isDirectory: true)
    }

    /// The five Crop samples the current set references (fixtures/README.md).
    public static let referencedCropSampleNames = [
        "NA_DP2SG_132_top_loop_tinz_and_needles_full [2026-12-18 125232].wav",
        "NA_DP2SG_132_top_loop_tinz_and_needles_full [2026-12-18 125736].wav",
        "NA_DP2SG_132_top_loop_tinz_and_needles_full [2026-12-18 125930].wav",
        "NA_DP2SG_132_top_loop_tinz_and_needles_full [2026-12-18 130106].wav",
        "NA_DP2SG_135_drum_loop_full_christen [2026-12-18 125041].wav",
    ]

    public static var referencedCropSampleURLs: [URL] {
        let crop = triplePoint
            .appendingPathComponent("Samples", isDirectory: true)
            .appendingPathComponent("Processed", isDirectory: true)
            .appendingPathComponent("Crop", isDirectory: true)
        return referencedCropSampleNames.map { crop.appendingPathComponent($0) }
    }

    public static let unusedStemSampleName =
        "RKU_RTJ5_70_songstarter_loop_tape_watch_me_vocal_top [2026-10-23 224128] (Vocals).wav"

    /// The one fixture audio file long enough for a 3 s short-term window: 24-bit stereo 44.1 kHz.
    public static var vocalStemURL: URL {
        triplePoint
            .appendingPathComponent("Samples/Processed/Stems", isDirectory: true)
            .appendingPathComponent(unusedStemSampleName)
    }

    public static var vocalStemExists: Bool {
        FileManager.default.fileExists(atPath: vocalStemURL.path)
    }
}
