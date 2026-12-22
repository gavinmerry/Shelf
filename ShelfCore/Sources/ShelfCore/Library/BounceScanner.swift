import Foundation

/// Finds the audio files a user has exported into a project folder (DESIGN.md 4.9).
///
/// Only path, size and modification time: hashing, decoding and loudness analysis belong elsewhere.
public enum BounceScanner {
    /// `relativeComponents` is the file's path relative to the project folder, file name last.
    static func isBounce(relativeComponents: [String]) -> Bool {
        let directories = relativeComponents.dropLast()
        return !directories.contains(ProjectLayout.samplesFolderName)
            && !directories.contains(ProjectLayout.backupFolderName)
            && !directories.contains(ProjectLayout.projectInfoFolderName)
    }

    /// Bounces of a single project, found on demand.
    ///
    /// Descends the whole project folder apart from `Samples/`, `Backup/`,
    /// `Ableton Project Info/`, hidden folders, packages, and any nested project folder (whose
    /// bounces belong to that project instead).
    public static func bounces(
        inProjectFolder folder: URL,
        audioFileExtensions: Set<String> = ProjectLayout.audioFileExtensions
    ) throws -> [DiscoveredBounce] {
        let fileManager = FileManager()
        let rootKey = PathKey.make(folder.resolvingSymlinksInPath())
        let root = URL(fileURLWithPath: rootKey, isDirectory: true)
        let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true }
        )
        guard let enumerator else { return [] }

        let facts = FileFacts()
        var found: [DiscoveredBounce] = []

        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            let name = url.lastPathComponent
            if name.hasPrefix(".") {
                enumerator.skipDescendants()
                continue
            }

            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory {
                if name == ProjectLayout.samplesFolderName
                    || name == ProjectLayout.backupFolderName
                    || name == ProjectLayout.projectInfoFolderName
                    || ProjectLayout.packageDirectoryExtensions.contains(url.pathExtension.lowercased())
                    || facts.exists(url.appendingPathComponent(ProjectLayout.projectInfoFolderName)) {
                    enumerator.skipDescendants()
                }
                continue
            }

            guard audioFileExtensions.contains(url.pathExtension.lowercased()) else { continue }
            found.append(DiscoveredBounce(file: facts.read(url)))
        }

        return found.sorted { $0.url.path < $1.url.path }
    }
}
