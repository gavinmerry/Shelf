import Foundation

/// Audio files sitting in a project's `Samples/` folder that none of its sets reference
/// (DESIGN.md 4.10). The archive step offers to leave these out of the zip.
public enum UnusedSampleFinder {
    /// `referencedSamples` are the resolved sample locations of the project's sets, which the
    /// caller gets from the `.als` parser.
    public static func unusedFiles(
        inProjectFolder folder: URL,
        referencedSamples: some Sequence<URL>,
        audioFileExtensions: Set<String> = ProjectLayout.audioFileExtensions
    ) throws -> [DiscoveredFile] {
        var referenced = Set<String>()
        for sample in referencedSamples {
            referenced.insert(PathKey.make(sample))
            // A sample may have been resolved through a symlinked root (/tmp vs /private/tmp),
            // in which case the literal paths differ for the same file.
            referenced.insert(PathKey.make(sample.resolvingSymlinksInPath()))
        }

        let samplesFolder = URL(fileURLWithPath: PathKey.make(folder.resolvingSymlinksInPath()), isDirectory: true)
            .appendingPathComponent(ProjectLayout.samplesFolderName, isDirectory: true)

        let fileManager = FileManager()
        let enumerator = fileManager.enumerator(
            at: samplesFolder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, _ in true }
        )
        guard let enumerator else { return [] }

        let facts = FileFacts()
        var unused: [DiscoveredFile] = []

        while let url = enumerator.nextObject() as? URL {
            try Task.checkCancellation()
            if url.lastPathComponent.hasPrefix(".") {
                enumerator.skipDescendants()
                continue
            }
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDirectory {
                if ProjectLayout.packageDirectoryExtensions.contains(url.pathExtension.lowercased()) {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard audioFileExtensions.contains(url.pathExtension.lowercased()) else { continue }

            let key = PathKey.make(url)
            if referenced.contains(key) { continue }
            if referenced.contains(PathKey.make(url.resolvingSymlinksInPath())) { continue }
            unused.append(facts.read(url))
        }

        return unused.sorted { $0.url.path < $1.url.path }
    }

    /// Same thing, with the sample references pulled from the project's sets by `provider`.
    ///
    /// Live's auto-backups are excluded by default: DESIGN.md 4.10 asks what *the sets* use, and a
    /// backup that still points at a file the user has since removed would hide it.
    public static func unusedFiles(
        in project: DiscoveredProject,
        using provider: some SetSampleReferenceProviding,
        includingBackups: Bool = false,
        audioFileExtensions: Set<String> = ProjectLayout.audioFileExtensions
    ) throws -> [DiscoveredFile] {
        var referenced: [URL] = []
        let urls = project.sets.map(\.url) + (includingBackups ? project.backups.map(\.url) : [])
        for url in urls {
            try Task.checkCancellation()
            referenced.append(contentsOf: try provider.referencedSampleURLs(forSetAt: url))
        }
        return try unusedFiles(
            inProjectFolder: project.folder,
            referencedSamples: referenced,
            audioFileExtensions: audioFileExtensions
        )
    }
}
