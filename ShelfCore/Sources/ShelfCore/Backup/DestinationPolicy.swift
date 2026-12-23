import Foundation

/// Why a folder cannot be a destination. Each case carries the path that conflicts, so the UI can
/// name it rather than saying "invalid folder".
public enum DestinationRejection: Equatable, Sendable {
    case notAnAbsolutePath
    case insideLibraryFolder(String)
    case insideProjectFolder(String)
    case sameAsDestination(String)
    case insideDestination(String)
    case containsDestination(String)
    case insideApplicationSupport(String)

    /// Sentence case, no trailing full stop, naming the folder that conflicts: the house style for
    /// the warnings in `design/source`.
    public var message: String {
        switch self {
        case .notAnAbsolutePath:
            "That is not a folder Shelf can write to"
        case .insideLibraryFolder(let path):
            "That folder is inside the library folder \(path). Backups have to live outside the "
                + "folders Shelf scans, or Shelf would end up backing up its own backups"
        case .insideProjectFolder(let path):
            "That folder is inside the project \(path). Shelf never writes into a project folder"
        case .sameAsDestination(let path):
            "\(path) is already a destination"
        case .insideDestination(let path):
            "That folder is inside the destination \(path). Two destinations cannot share a store"
        case .containsDestination(let path):
            "That folder contains the destination \(path). Two destinations cannot share a store"
        case .insideApplicationSupport(let path):
            "That folder is inside Shelf's own data folder \(path)"
        }
    }
}

/// The paths a candidate destination is checked against. The caller supplies them — nothing here
/// reads the database or the disk.
public struct DestinationPolicyContext: Sendable, Equatable {
    public var libraryFolderPaths: [String]
    /// Known project folders, from `project.folder_path`. Supplied rather than discovered: deciding
    /// this by looking for an `Ableton Project Info/` on disk would make the policy do I/O, and the
    /// database already knows every project Shelf has seen.
    public var projectFolderPaths: [String]
    public var destinationPaths: [String]
    /// `~/Library/Application Support/Shelf`, where Shelf's own database and staging live.
    public var applicationSupportPath: String?

    public init(
        libraryFolderPaths: [String] = [],
        projectFolderPaths: [String] = [],
        destinationPaths: [String] = [],
        applicationSupportPath: String? = nil
    ) {
        self.libraryFolderPaths = libraryFolderPaths
        self.projectFolderPaths = projectFolderPaths
        self.destinationPaths = destinationPaths
        self.applicationSupportPath = applicationSupportPath
    }
}

/// Decides whether a folder may become a backup or archive destination.
///
/// This exists because of DESIGN.md principles 1 and 2. Shelf creates a `Shelf Backups/` folder
/// inside every destination; if the destination sits inside a library folder or a project, that
/// folder lands in a tree Shelf scans and promises never to write into — and the next snapshot
/// would start copying the object store into itself.
///
/// Pure path arithmetic on normalised strings: no `FileManager`, no `stat`, so every case is a
/// unit test rather than a drive you have to plug in.
public enum DestinationPolicy {
    /// `nil` when the folder is acceptable. Checks run in the order the cases are listed, so the
    /// message names the most specific conflict.
    public static func rejection(
        forCandidatePath candidate: String,
        in context: DestinationPolicyContext
    ) -> DestinationRejection? {
        guard candidate.hasPrefix("/") else { return .notAnAbsolutePath }
        let key = PathKey.normalise(candidate)
        guard key.count > 1 else { return .notAnAbsolutePath }

        for path in context.destinationPaths {
            let other = PathKey.normalise(path)
            if other == key { return .sameAsDestination(other) }
        }
        if let support = context.applicationSupportPath,
           let conflict = nearestContaining(key, in: [support]) {
            return .insideApplicationSupport(conflict)
        }
        if let conflict = nearestContaining(key, in: context.libraryFolderPaths) {
            return .insideLibraryFolder(conflict)
        }
        if let conflict = nearestContaining(key, in: context.projectFolderPaths) {
            return .insideProjectFolder(conflict)
        }
        if let conflict = nearestContaining(key, in: context.destinationPaths) {
            return .insideDestination(conflict)
        }
        if let conflict = firstContained(by: key, in: context.destinationPaths) {
            return .containsDestination(conflict)
        }
        return nil
    }

    public static func isAcceptable(
        _ candidate: String,
        in context: DestinationPolicyContext
    ) -> Bool {
        rejection(forCandidatePath: candidate, in: context) == nil
    }

    /// The deepest path in `folders` that is `key` itself or an ancestor of it.
    private static func nearestContaining(_ key: String, in folders: [String]) -> String? {
        var deepest: String?
        for folder in folders {
            let root = PathKey.normalise(folder)
            guard root.count > 1, PathKey.relativeComponents(of: key, under: root) != nil else { continue }
            if deepest == nil || root.count > deepest!.count { deepest = root }
        }
        return deepest
    }

    /// The first path in `folders` that lies strictly inside `key`.
    private static func firstContained(by key: String, in folders: [String]) -> String? {
        for folder in folders {
            let other = PathKey.normalise(folder)
            guard other != key else { continue }
            if PathKey.relativeComponents(of: other, under: key) != nil { return other }
        }
        return nil
    }
}
