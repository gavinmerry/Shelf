import Foundation

/// A scratch tree that is removed when `body` returns. Nothing is ever written into `fixtures/`
/// (CLAUDE.md), so every test that writes starts from one of these.
public func withTemporaryFolder<T>(_ body: (TemporaryFolder) throws -> T) throws -> T {
    let folder = try TemporaryFolder()
    defer { folder.remove() }
    return try body(folder)
}

public struct TemporaryFolder: Sendable {
    public let url: URL
    /// Computed, not stored: `FileManager` is not `Sendable`, and this struct is handed to
    /// `@Sendable` test closures.
    private var fileManager: FileManager { FileManager() }

    public init(prefix: String = "shelf-tests") throws {
        url = FileManager().temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager().createDirectory(at: url, withIntermediateDirectories: true)
    }

    public func remove() {
        try? fileManager.removeItem(at: url)
    }

    @discardableResult
    public func makeDirectory(_ relativePath: String) throws -> URL {
        let target = url.appendingPathComponent(relativePath, isDirectory: true)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        return target
    }

    @discardableResult
    public func makeFile(
        _ relativePath: String,
        contents: String = "x",
        modified: Date? = nil
    ) throws -> URL {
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

    /// A writable copy of the read-only fixture project, which is the only way a test is allowed to
    /// exercise anything that writes.
    @discardableResult
    public func copyFixtureProject(to relativePath: String) throws -> URL {
        let target = url.appendingPathComponent(relativePath, isDirectory: true)
        try fileManager.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try fileManager.copyItem(at: ShelfFixtures.triplePoint, to: target)
        return target
    }
}
