import Foundation

/// Finds plugin bundles under a plug-in root.
///
/// The scan must recurse: vendors nest bundles in subfolders, and a depth-1 scan
/// silently misses roughly 10% of what is installed. Descent stops at a directory
/// whose name carries the bundle extension, so the bundle's own guts are never walked.
public enum PluginBundleLocator {
    public static let defaultMaxDepth = 8

    public static func bundles(
        withExtension pathExtension: String,
        under root: URL,
        fileManager: FileManager = .default,
        maxDepth: Int = defaultMaxDepth
    ) -> [URL] {
        bundles(withExtension: pathExtension, under: [root], fileManager: fileManager, maxDepth: maxDepth)
    }

    public static func bundles(
        withExtension pathExtension: String,
        under roots: [URL],
        fileManager: FileManager = .default,
        maxDepth: Int = defaultMaxDepth
    ) -> [URL] {
        let suffix = "." + pathExtension
        var found: [URL] = []
        var seenBundles = Set<String>()
        var visitedDirectories = Set<String>()
        var stack: [(url: URL, depth: Int)] = roots.map { ($0, 0) }

        while let (directory, depth) = stack.popLast() {
            // Symlinked vendor folders are common; the resolved path keeps a loop finite.
            let canonical = CanonicalPath.resolve(directory)
            guard visitedDirectories.insert(canonical).inserted else { continue }

            let entries = (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []

            for entry in entries {
                let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                guard isDirectory else { continue }

                if entry.lastPathComponent.hasSuffix(suffix) {
                    if seenBundles.insert(entry.standardizedFileURL.path).inserted {
                        found.append(entry)
                    }
                    continue
                }

                if depth + 1 <= maxDepth {
                    stack.append((entry, depth + 1))
                }
            }
        }

        return found
    }
}
