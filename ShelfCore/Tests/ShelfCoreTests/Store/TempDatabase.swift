import Foundation
@testable import ShelfCore

/// Every store test gets its own database in a temp folder. The real
/// `~/Library/Application Support/Shelf/library.db` is never opened by the tests.
func withTempDatabase<T>(_ body: @Sendable (ShelfDatabase) async throws -> T) async throws -> T {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("shelf-store-tests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try ShelfDatabase(fileURL: directory.appendingPathComponent("library.db"))
    return try await body(database)
}

func makeProject(
    _ database: ShelfDatabase,
    folderPath: String = "/tmp/Projects/Night Bus Home",
    displayName: String = "Night Bus Home"
) async throws -> Int64 {
    try await database.library.save(
        ProjectScanInput(folderPath: folderPath, displayName: displayName))
}

/// The real fixture, read-only (CLAUDE.md: never modify it, never write into it).
enum Fixture {
    static let projectFolder: URL = {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while directory.path != "/" {
            let candidate = directory
                .appendingPathComponent("fixtures", isDirectory: true)
                .appendingPathComponent("Triple Point - UKG Idea 2", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            directory = directory.deletingLastPathComponent()
        }
        fatalError("Could not find the fixtures folder above \(#filePath)")
    }()

    static var currentSetPath: String {
        projectFolder
            .appendingPathComponent("Triple Point - UKG Idea 2.als")
            .path
    }

    /// The four Live auto-backups, oldest first (fixtures/README.md).
    static func backupSetPaths() throws -> [String] {
        let backups = projectFolder.appendingPathComponent("Backup", isDirectory: true)
        return try FileManager.default
            .contentsOfDirectory(atPath: backups.path)
            .filter { $0.hasSuffix(".als") }
            .sorted()
            .map { backups.appendingPathComponent($0).path }
    }

    static func attributes(ofFileAt path: String) throws -> (size: Int64, mtime: Double) {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return (size, mtime)
    }
}
