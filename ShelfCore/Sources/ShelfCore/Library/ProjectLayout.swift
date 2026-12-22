import Foundation

/// The fixed vocabulary of an Ableton Live project folder, plus the file kinds Shelf cares about.
public enum ProjectLayout {
    public static let projectInfoFolderName = "Ableton Project Info"
    public static let backupFolderName = "Backup"
    public static let samplesFolderName = "Samples"
    public static let setFileExtension = "als"

    /// A Live *pack* library carries this alongside its `Ableton Project Info/` (DESIGN.md 4.1).
    public static let packFolderInfoName = "Ableton Folder Info"

    /// Folder names that are pack content whatever they contain (DESIGN.md 4.1, decided 2026-12-20).
    public static let packLibraryFolderNames: Set<String> = ["Factory Packs"]

    /// DESIGN.md 4.9. Lower-cased, compared against a lower-cased path extension.
    public static let audioFileExtensions: Set<String> = ["wav", "aif", "aiff", "flac", "mp3", "m4a"]

    /// Directories with these extensions are opaque: yielded, never descended into.
    public static let packageDirectoryExtensions: Set<String> = [
        "app", "bundle", "framework", "plugin", "component",
        "vst", "vst3", "clap", "kext",
        "photoslibrary", "musiclibrary", "logicx",
    ]

    public static func isAudioFile(_ url: URL) -> Bool {
        audioFileExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isSetFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == setFileExtension
    }

    /// `~/Music/Ableton/User Library`, Live's default. The real root is a Live preference, which
    /// Shelf does not read yet, so callers that know better should inject their own.
    public static var defaultUserLibraryRoot: URL {
        abletonFolder.appendingPathComponent("User Library", isDirectory: true)
    }

    /// Where Live installs pack content, used only to classify a sample as Core Library / Pack.
    public static var defaultPackRoots: [URL] {
        [abletonFolder.appendingPathComponent("Factory Packs", isDirectory: true)]
    }

    static var abletonFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Music", isDirectory: true)
            .appendingPathComponent("Ableton", isDirectory: true)
    }

    /// `true` when `url` is pack content rather than a project: named `Factory Packs`, or holding
    /// an `Ableton Folder Info/` (DESIGN.md 4.1). One `stat` per directory, so it is cheap enough
    /// to ask for every folder a scan is about to descend into.
    public static func isPackLibraryFolder(
        _ url: URL,
        names: Set<String> = packLibraryFolderNames,
        fileManager: FileManager = FileManager()
    ) -> Bool {
        if names.contains(url.lastPathComponent) { return true }
        return isDirectory(url.appendingPathComponent(packFolderInfoName), fileManager: fileManager)
    }

    /// The project folder a set belongs to, worked out from the path alone (DESIGN.md 4.1): the
    /// nearest ancestor holding an `Ableton Project Info/`, else the set's own folder — or the
    /// folder above it when the set sits in `Backup/`.
    ///
    /// `RelativePath` inside an `.als` is relative to *this* folder, not to the file, which is why
    /// a set in `Templates/` or `Backup/` cannot resolve its samples against its own directory.
    public static func projectFolder(forSetAt url: URL, fileManager: FileManager = FileManager()) -> URL {
        let folder = url.deletingLastPathComponent()
        var candidate = folder
        while candidate.path != "/", !candidate.path.isEmpty {
            if isDirectory(candidate.appendingPathComponent(projectInfoFolderName), fileManager: fileManager) {
                return candidate
            }
            let parent = candidate.deletingLastPathComponent()
            if parent.path == candidate.path { break }
            candidate = parent
        }
        if folder.lastPathComponent == backupFolderName {
            return folder.deletingLastPathComponent()
        }
        return folder
    }

    static func isDirectory(_ url: URL, fileManager: FileManager = FileManager()) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = fileManager.fileExists(
            atPath: url.path(percentEncoded: false),
            isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}

/// Absolute, standardised, Unicode-precomposed path strings.
///
/// Live stores sample paths as text inside the `.als` while the file system hands back names from
/// the directory; on a Mac those two can disagree on Unicode normalisation for the same file, so
/// every path that is compared or used as a dictionary key goes through here first.
enum PathKey {
    static func make(_ url: URL) -> String {
        normalise(url.standardizedFileURL.path(percentEncoded: false))
    }

    static func normalise(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed.precomposedStringWithCanonicalMapping
    }

    static func url(_ key: String) -> URL {
        URL(fileURLWithPath: key)
    }

    static func parent(of key: String) -> String? {
        guard let slash = key.lastIndex(of: "/"), slash != key.startIndex else { return nil }
        return String(key[key.startIndex..<slash])
    }

    static func lastComponent(of key: String) -> String {
        guard let slash = key.lastIndex(of: "/") else { return key }
        return String(key[key.index(after: slash)...])
    }

    static func depth(of key: String) -> Int {
        key.reduce(0) { $1 == "/" ? $0 + 1 : $0 }
    }

    /// `nil` when `key` is not inside `root`. An empty array means they are the same path.
    static func relativeComponents(of key: String, under root: String) -> [String]? {
        if key == root { return [] }
        guard key.hasPrefix(root), key.dropFirst(root.count).hasPrefix("/") else { return nil }
        return key.dropFirst(root.count + 1).split(separator: "/").map(String.init)
    }

    /// The deepest member of `folders` that contains `key`, or `nil` if none does.
    static func nearestAncestor(of key: String, in folders: Set<String>) -> String? {
        var current = key
        while let parent = PathKey.parent(of: current) {
            if folders.contains(parent) { return parent }
            current = parent
        }
        return nil
    }
}
