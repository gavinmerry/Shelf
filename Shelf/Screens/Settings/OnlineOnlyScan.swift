import Foundation

/// Finds files a cloud app is keeping online-only, so the Settings tip can say whether the
/// problem is real instead of warning about it in the abstract (DESIGN.md §3.5).
///
/// Reading resource values never pulls a file down. Shelf only looks (principle 1).
enum OnlineOnlyScan {
    struct Result: Equatable, Sendable {
        var countsByFolder: [String: Int] = [:]
        var filesExamined = 0
        /// True when the budget ran out, so "none found" means "none found so far".
        var stoppedEarly = false

        var total: Int { countsByFolder.values.reduce(0, +) }

        func count(forFolder path: String) -> Int? { countsByFolder[path] }
    }

    /// A library of 200-odd projects is tens of thousands of files. Walking all of them on
    /// every visit to Settings is not worth it, so the check is capped and says when it stopped.
    static let defaultFileBudget = 40_000

    private static let resourceKeys: Set<URLResourceKey> = [
        .isRegularFileKey,
        .isDirectoryKey,
        .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
        .fileSizeKey,
        .totalFileAllocatedSizeKey,
    ]

    /// Folders that carry a directory extension and are never worth descending into. Note that
    /// `skipsPackageDescendants` is *not* used: ordinary Live folders carry the Finder bundle
    /// bit and that option silently hides real files (DESIGN.md §4.1).
    private static let opaqueDirectoryExtensions: Set<String> = [
        "app", "bundle", "component", "vst", "vst3", "framework", "plugin", "kext", "photoslibrary",
    ]

    nonisolated static func run(folders: [String], fileBudget: Int = defaultFileBudget) -> Result {
        var result = Result()
        var examined = 0

        for path in folders {
            var found = 0
            let root = URL(fileURLWithPath: path, isDirectory: true)
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles])
            else {
                result.countsByFolder[path] = 0
                continue
            }

            for case let url as URL in enumerator {
                guard let values = try? url.resourceValues(forKeys: resourceKeys) else { continue }
                if values.isDirectory == true {
                    if opaqueDirectoryExtensions.contains(url.pathExtension.lowercased()) {
                        enumerator.skipDescendants()
                    }
                    continue
                }
                guard values.isRegularFile == true else { continue }

                examined += 1
                if isOnlineOnly(values) { found += 1 }
                if examined >= fileBudget {
                    result.stoppedEarly = true
                    break
                }
            }

            result.countsByFolder[path] = found
            if result.stoppedEarly { break }
        }

        result.filesExamined = examined
        return result
    }

    /// Two shapes of placeholder: iCloud Drive reports it directly, while a File Provider
    /// extension leaves a dataless file whose logical size is real but which occupies no blocks.
    private nonisolated static func isOnlineOnly(_ values: URLResourceValues) -> Bool {
        if values.isUbiquitousItem == true, values.ubiquitousItemDownloadingStatus == .notDownloaded {
            return true
        }
        if let size = values.fileSize, size > 0, let allocated = values.totalFileAllocatedSize, allocated == 0 {
            return true
        }
        return false
    }
}
