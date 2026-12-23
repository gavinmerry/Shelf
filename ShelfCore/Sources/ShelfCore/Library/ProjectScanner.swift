import Foundation

/// Walks one or more library roots and reports the Ableton projects inside them (DESIGN.md 4.1).
///
/// One pass over the tree collects candidates; project membership is decided afterwards, so the
/// result does not depend on the order the file system hands back directory entries.
public struct ProjectScanner: Sendable {
    public struct Options: Sendable {
        /// Collect bounces (DESIGN.md 4.9) during the same pass.
        ///
        /// Off by default: a Live *pack* root can also carry an `Ableton Project Info/`, and on the
        /// user's Mac one such folder holds 160k audio files that are pack content, not bounces.
        /// The library scan stays cheap; `BounceScanner` fetches a single project's bounces instead.
        public var discoversBounces: Bool
        /// Keep project folders that contain no `.als` at all (12 of the user's 211).
        public var includesEmptyProjects: Bool
        /// Skip Live pack content (DESIGN.md 4.1, decided 2026-12-20).
        ///
        /// On by default: `Factory Packs` carries its own `Ableton Project Info/`, so without this
        /// it is one "project" wrapping 186 nested project folders and 160,334 audio files. The
        /// folder is pruned before it is descended into, which is also where the time is saved.
        public var excludesPackLibraries: Bool
        /// Folder names treated as pack content whatever they contain.
        public var packLibraryFolderNames: Set<String>
        public var audioFileExtensions: Set<String>
        public var packageDirectoryExtensions: Set<String>
        /// Extra directory names never descended into. `Samples` is a reasonable addition when
        /// only sets are wanted.
        public var prunedDirectoryNames: Set<String>
        /// How many directory entries between progress callbacks.
        public var progressInterval: Int

        public init(
            discoversBounces: Bool = false,
            includesEmptyProjects: Bool = false,
            excludesPackLibraries: Bool = true,
            packLibraryFolderNames: Set<String> = ProjectLayout.packLibraryFolderNames,
            audioFileExtensions: Set<String> = ProjectLayout.audioFileExtensions,
            packageDirectoryExtensions: Set<String> = ProjectLayout.packageDirectoryExtensions,
            prunedDirectoryNames: Set<String> = [],
            progressInterval: Int = 1_000
        ) {
            self.discoversBounces = discoversBounces
            self.includesEmptyProjects = includesEmptyProjects
            self.excludesPackLibraries = excludesPackLibraries
            self.packLibraryFolderNames = packLibraryFolderNames
            self.audioFileExtensions = audioFileExtensions
            self.packageDirectoryExtensions = packageDirectoryExtensions
            self.prunedDirectoryNames = prunedDirectoryNames
            self.progressInterval = progressInterval
        }
    }

    public var options: Options

    public init(options: Options = Options()) {
        self.options = options
    }

    /// Scans `roots`, which the caller supplies (nothing here reads a hard-coded location).
    ///
    /// Blocking and potentially slow — the user's library is ~670k directory entries — so run it
    /// off the main actor. Throws `CancellationError` when the surrounding `Task` is cancelled.
    public func scan(
        roots: [URL],
        progress: (ScanProgress) -> Void = { _ in }
    ) throws -> [DiscoveredProject] {
        try Task.checkCancellation()
        var walk = try walkRoots(roots, progress: progress)
        addFallbackProjects(to: &walk)

        let projectFolders = walk.projectInfoFolders.union(walk.fallbackFolders)
        var projects = try assemble(walk: walk, projectFolders: projectFolders)
        if !options.includesEmptyProjects {
            projects.removeAll { $0.sets.isEmpty && $0.backups.isEmpty }
        }
        projects.sort { PathKey.make($0.folder) < PathKey.make($1.folder) }

        progress(ScanProgress(
            entriesVisited: walk.entriesVisited,
            projectsFound: projects.count,
            setFilesFound: walk.setFileKeys.count,
            currentPath: nil,
            isFinished: true
        ))
        return projects
    }

    // MARK: - Pass one

    private struct Walk {
        var projectInfoFolders: Set<String> = []
        var fallbackFolders: Set<String> = []
        var setFileKeys: [String] = []
        var audioFileKeys: [String] = []
        var entriesVisited = 0
    }

    private func walkRoots(_ roots: [URL], progress: (ScanProgress) -> Void) throws -> Walk {
        let fileManager = FileManager()
        var walk = Walk()
        var lastReported = 0

        for root in roots {
            // Symlinks are resolved up front: the enumerator will not traverse a symlinked root,
            // and FSEvents reports resolved paths, so canonical roots keep the two comparable.
            let rootKey = PathKey.make(root.resolvingSymlinksInPath())
            // Checked for the root too, so scanning `~/Music/Ableton` and scanning its children
            // one by one cannot disagree about what is pack content.
            if isPackLibrary(URL(fileURLWithPath: rootKey, isDirectory: true), fileManager: fileManager) {
                continue
            }
            let enumerator = fileManager.enumerator(
                at: URL(fileURLWithPath: rootKey, isDirectory: true),
                includingPropertiesForKeys: [.isDirectoryKey],
                // Not `.skipsPackageDescendants`: two Live packs on the user's Mac
                // ("Convolution Reverb", "Granulator III") carry the Finder bundle bit, so macOS
                // calls them packages and that option silently hides the sets inside them.
                // Pruning by extension instead is predictable.
                options: [.skipsHiddenFiles],
                errorHandler: { _, _ in true }
            )
            guard let enumerator else { continue }

            while let url = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                walk.entriesVisited += 1

                let name = url.lastPathComponent
                // Belt and braces with .skipsHiddenFiles: covers the fixture's .MAKID folder and
                // every other unknown dot-folder (DESIGN.md principle 2).
                if name.hasPrefix(".") {
                    enumerator.skipDescendants()
                    continue
                }

                let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDirectory {
                    if name == DestinationLayout.storeFolderName {
                        // A backup destination inside a library root is refused when it is added
                        // (`DestinationPolicy`), but a folder can become a library root after the
                        // fact. Pruning unconditionally stops a scan walking an object store —
                        // hundreds of thousands of hashed files — and stops a snapshot copying
                        // itself.
                        enumerator.skipDescendants()
                    } else if isPackLibrary(url, fileManager: fileManager) {
                        // Pruned before the `Ableton Project Info/` inside it is ever seen, so the
                        // pack never registers as a project either.
                        enumerator.skipDescendants()
                    } else if name == ProjectLayout.projectInfoFolderName {
                        if let parent = PathKey.parent(of: PathKey.make(url)) {
                            walk.projectInfoFolders.insert(parent)
                        }
                        enumerator.skipDescendants()
                    } else if options.prunedDirectoryNames.contains(name)
                                || options.packageDirectoryExtensions.contains(url.pathExtension.lowercased()) {
                        enumerator.skipDescendants()
                    }
                } else {
                    let ext = url.pathExtension.lowercased()
                    if ext == ProjectLayout.setFileExtension {
                        walk.setFileKeys.append(PathKey.make(url))
                    } else if options.discoversBounces, options.audioFileExtensions.contains(ext) {
                        walk.audioFileKeys.append(PathKey.make(url))
                    }
                }

                if walk.entriesVisited - lastReported >= max(1, options.progressInterval) {
                    lastReported = walk.entriesVisited
                    progress(ScanProgress(
                        entriesVisited: walk.entriesVisited,
                        projectsFound: walk.projectInfoFolders.count,
                        setFilesFound: walk.setFileKeys.count,
                        currentPath: PathKey.parent(of: PathKey.make(url)),
                        isFinished: false
                    ))
                }
            }
        }
        return walk
    }

    private func isPackLibrary(_ url: URL, fileManager: FileManager) -> Bool {
        guard options.excludesPackLibraries else { return false }
        return ProjectLayout.isPackLibraryFolder(
            url,
            names: options.packLibraryFolderNames,
            fileManager: fileManager)
    }

    // MARK: - Pass two

    /// DESIGN.md 4.1's fallback: an `.als` with no `Ableton Project Info/` ancestor makes its own
    /// folder the project. Shallowest first, so a set beside a `Templates/` subfolder claims the
    /// whole folder rather than the two becoming separate projects.
    private func addFallbackProjects(to walk: inout Walk) {
        let ordered = walk.setFileKeys.sorted {
            let left = PathKey.depth(of: $0), right = PathKey.depth(of: $1)
            return left == right ? $0 < $1 : left < right
        }
        var known = walk.projectInfoFolders
        for key in ordered {
            if PathKey.nearestAncestor(of: key, in: known) != nil { continue }
            guard var folder = PathKey.parent(of: key) else { continue }
            // A lone `Backup/` with no project info above it: the project is the folder above it,
            // never `Backup` itself.
            if PathKey.lastComponent(of: folder) == ProjectLayout.backupFolderName,
               let above = PathKey.parent(of: folder) {
                folder = above
            }
            walk.fallbackFolders.insert(folder)
            known.insert(folder)
        }
    }

    private func assemble(walk: Walk, projectFolders: Set<String>) throws -> [DiscoveredProject] {
        var setsByProject: [String: [DiscoveredSet]] = [:]
        var backupsByProject: [String: [DiscoveredBackup]] = [:]
        var bouncesByProject: [String: [DiscoveredBounce]] = [:]
        let facts = FileFacts()

        for key in walk.setFileKeys {
            try Task.checkCancellation()
            guard let project = PathKey.nearestAncestor(of: key, in: projectFolders),
                  let relative = PathKey.relativeComponents(of: key, under: project)
            else { continue }
            let file = facts.read(PathKey.url(key))
            if relative.dropLast().contains(ProjectLayout.backupFolderName) {
                let parsed = BackupFileName.parse(file.url.lastPathComponent)
                backupsByProject[project, default: []].append(DiscoveredBackup(
                    file: file,
                    setName: parsed?.setName ?? file.name,
                    stamp: parsed?.stamp
                ))
            } else {
                setsByProject[project, default: []].append(DiscoveredSet(file: file))
            }
        }

        for key in walk.audioFileKeys {
            try Task.checkCancellation()
            guard let project = PathKey.nearestAncestor(of: key, in: projectFolders),
                  let relative = PathKey.relativeComponents(of: key, under: project),
                  BounceScanner.isBounce(relativeComponents: relative)
            else { continue }
            bouncesByProject[project, default: []].append(DiscoveredBounce(file: facts.read(PathKey.url(key))))
        }

        return projectFolders.map { folder in
            DiscoveredProject(
                folder: PathKey.url(folder),
                hasProjectInfoFolder: walk.projectInfoFolders.contains(folder),
                sets: ProjectScanner.sortedSets(setsByProject[folder] ?? []),
                backups: ProjectScanner.sortedBackups(backupsByProject[folder] ?? []),
                bounces: (bouncesByProject[folder] ?? []).sorted { $0.url.path < $1.url.path }
            )
        }
    }

    /// Most recently modified first, with the path breaking ties so a copied or checked-out
    /// project, where several sets share an mtime, still comes back in a stable order.
    static func sortedSets(_ sets: [DiscoveredSet]) -> [DiscoveredSet] {
        sets.sorted {
            $0.modified == $1.modified ? $0.url.path < $1.url.path : $0.modified > $1.modified
        }
    }

    /// Oldest first by the stamp in the file name. mtime is useless here: a checkout or a copy
    /// flattens it, while the stamp is the save time Live recorded.
    static func sortedBackups(_ backups: [DiscoveredBackup]) -> [DiscoveredBackup] {
        backups.sorted { lhs, rhs in
            switch (lhs.stamp, rhs.stamp) {
            case let (left?, right?):
                return left == right ? lhs.url.path < rhs.url.path : left < right
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            case (nil, nil):
                return lhs.url.path < rhs.url.path
            }
        }
    }
}

/// Reads size and modification time once per path.
struct FileFacts {
    private let fileManager = FileManager()

    func read(_ url: URL) -> DiscoveredFile {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return DiscoveredFile(
            url: url,
            size: Int64(values?.fileSize ?? 0),
            modified: values?.contentModificationDate ?? .distantPast
        )
    }

    func exists(_ url: URL) -> Bool {
        fileManager.fileExists(atPath: url.path(percentEncoded: false))
    }
}
