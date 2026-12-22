import Foundation

/// Injectable existence probe. Tests must be able to replace it: on the developer's
/// Mac every absolute `Path` in the fixture really exists, so injecting only the
/// roots hides every missing sample.
public protocol FileExistenceChecking: Sendable {
    func fileExists(atPath path: String) -> Bool
}

public struct FileManagerExistenceChecker: FileExistenceChecking {
    public init() {}

    public func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }
}

public struct ALSSampleRoots: Sendable, Equatable {
    public var projectFolder: URL?
    /// Defaults to `~/Music/Ableton/User Library` in Live; always injected here.
    public var userLibrary: URL?
    /// Live Pack and Core Library folders, plus the Live app bundle, if known.
    public var packRoots: [URL]

    public init(projectFolder: URL? = nil, userLibrary: URL? = nil, packRoots: [URL] = []) {
        self.projectFolder = projectFolder
        self.userLibrary = userLibrary
        self.packRoots = packRoots
    }
}

public enum ALSSampleLocation: String, Sendable, Equatable {
    case inProject
    case library
    case corePackOrLibrary
    case missing
    /// A `SampleRef/FileRef` carrying no path and no relative path — an empty sample slot
    /// (an unfilled Drum Rack cell, for example), not a file that has gone astray. Four of these
    /// turn up in the real library; warning about them would be a false positive, which DESIGN.md 10
    /// forbids outright.
    case unspecified
}

public struct ALSResolvedSample: Sendable, Equatable {
    public var reference: ALSSampleRef
    public var referenceCount: Int
    public var resolvedPath: String?
    public var location: ALSSampleLocation
    public var candidatePaths: [String]

    public init(
        reference: ALSSampleRef,
        referenceCount: Int,
        resolvedPath: String?,
        location: ALSSampleLocation,
        candidatePaths: [String]
    ) {
        self.reference = reference
        self.referenceCount = referenceCount
        self.resolvedPath = resolvedPath
        self.location = location
        self.candidatePaths = candidatePaths
    }

    public var isMissing: Bool { location == .missing }

    public var fileName: String? { reference.fileName }

    public var displayPath: String {
        if let resolvedPath { return resolvedPath }
        if let path = reference.path, !path.isEmpty { return path }
        return reference.relativePath ?? ""
    }
}

public struct ALSSampleResolution: Sendable, Equatable {
    /// One entry per unique file, in first-seen order.
    public var samples: [ALSResolvedSample]
    /// Total `SampleRef/FileRef` elements seen, before de-duplication.
    public var referenceCount: Int

    public init(samples: [ALSResolvedSample], referenceCount: Int) {
        self.samples = samples
        self.referenceCount = referenceCount
    }

    public var uniqueCount: Int { samples.count }

    public func samples(in location: ALSSampleLocation) -> [ALSResolvedSample] {
        samples.filter { $0.location == location }
    }

    /// The only condition Shelf warns about.
    public var missing: [ALSResolvedSample] { samples(in: .missing) }

    public var missingCount: Int { missing.count }
}

/// Turns the raw `SampleRef/FileRef` records of a set into unique files on disk.
///
/// Resolution order is project-relative first, User Library second, absolute `Path`
/// last. The absolute path records the original project tree and points outside the
/// folder being scanned as soon as a project has been copied or moved.
public struct ALSSampleResolver: Sendable {
    public let roots: ALSSampleRoots
    public let fileExistence: any FileExistenceChecking

    public init(roots: ALSSampleRoots, fileExistence: any FileExistenceChecking = FileManagerExistenceChecker()) {
        self.roots = roots
        self.fileExistence = fileExistence
    }

    public func resolve(_ document: ALSDocument) -> ALSSampleResolution {
        resolve(document.sampleRefs)
    }

    public func resolve(_ references: [ALSSampleRef]) -> ALSSampleResolution {
        var order: [String] = []
        var byKey: [String: ALSResolvedSample] = [:]

        for reference in references {
            let candidates = candidatePaths(for: reference)
            let resolved = candidates.first { fileExistence.fileExists(atPath: $0) }
            let key = resolved ?? reference.referenceKey

            if byKey[key] != nil {
                byKey[key]?.referenceCount += 1
                continue
            }
            order.append(key)
            byKey[key] = ALSResolvedSample(
                reference: reference,
                referenceCount: 1,
                resolvedPath: resolved,
                location: classify(reference: reference, resolvedPath: resolved),
                candidatePaths: candidates
            )
        }

        return ALSSampleResolution(
            samples: order.compactMap { byKey[$0] },
            referenceCount: references.count
        )
    }

    static func hasAnyPathInformation(_ reference: ALSSampleRef) -> Bool {
        reference.path?.isEmpty == false || reference.relativePath?.isEmpty == false
    }

    func candidatePaths(for reference: ALSSampleRef) -> [String] {
        var candidates: [String] = []
        let relative = reference.relativePath ?? ""

        if !relative.isEmpty {
            switch reference.relativePathType {
            case 3:
                if let projectFolder = roots.projectFolder {
                    candidates.append(Self.join(projectFolder, relative))
                }
            case 6:
                if let userLibrary = roots.userLibrary {
                    candidates.append(Self.join(userLibrary, relative))
                }
            default:
                break
            }
        }

        if let path = reference.path, !path.isEmpty {
            candidates.append(URL(fileURLWithPath: path).standardizedFileURL.path)
        }

        var seen = Set<String>()
        return candidates.filter { seen.insert($0).inserted }
    }

    private func classify(reference: ALSSampleRef, resolvedPath: String?) -> ALSSampleLocation {
        guard let resolvedPath else {
            return Self.hasAnyPathInformation(reference) ? .missing : .unspecified
        }
        if let projectFolder = roots.projectFolder,
           Self.isUnder(resolvedPath, root: projectFolder) {
            return .inProject
        }
        if reference.isInsideLivePack { return .corePackOrLibrary }
        if roots.packRoots.contains(where: { Self.isUnder(resolvedPath, root: $0) }) {
            return .corePackOrLibrary
        }
        return .library
    }

    static func join(_ root: URL, _ relative: String) -> String {
        root.appendingPathComponent(relative).standardizedFileURL.path
    }

    static func isUnder(_ path: String, root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.path
        guard !rootPath.isEmpty else { return false }
        if path == rootPath { return true }
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        return path.hasPrefix(prefix)
    }
}
