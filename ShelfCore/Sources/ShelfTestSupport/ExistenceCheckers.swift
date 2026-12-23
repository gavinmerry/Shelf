import Foundation
import ShelfCore

/// Reports a file as present only when it exists *and* sits under one of the injected
/// roots. Without this, every absolute `Path` in the fixture resolves on the
/// developer's Mac and the expected missing samples vanish (fixtures/README.md).
public struct RootScopedExistenceChecker: FileExistenceChecking {
    public let roots: [String]

    public init(_ roots: [URL]) {
        self.roots = roots.map { $0.standardizedFileURL.path }
    }

    public func fileExists(atPath path: String) -> Bool {
        let isUnderARoot = roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        guard isUnderARoot else { return false }
        return FileManager.default.fileExists(atPath: path)
    }
}

/// Existence driven entirely by an explicit set of paths.
public struct StubExistenceChecker: FileExistenceChecking {
    public let existing: Set<String>

    public init(_ existing: some Sequence<String>) {
        self.existing = Set(existing)
    }

    public func fileExists(atPath path: String) -> Bool { existing.contains(path) }
}

/// Everything exists. Models the trap the resolver tests exist to catch.
public struct EverythingExistsChecker: FileExistenceChecking {
    public init() {}

    public func fileExists(atPath path: String) -> Bool { true }
}
