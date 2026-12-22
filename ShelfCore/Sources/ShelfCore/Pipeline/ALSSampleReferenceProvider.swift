import Foundation

/// `SetSampleReferenceProviding` over the real parser: parse the set, resolve its samples, hand
/// back where they actually are.
///
/// This is the seam the `Library` code was written against (`UnusedSampleFinder`, archive collect).
/// Everything it needs is injectable, because on the developer's Mac every absolute `Path` in a set
/// really exists and a test that injects only the roots sees no missing samples at all.
public struct ALSSampleReferenceProvider: SetSampleReferenceProviding {
    /// `nil` means "work it out from each set's path" (`ProjectLayout.projectFolder(forSetAt:)`),
    /// which is what a caller holding one set URL and nothing else wants.
    public var projectFolder: URL?
    public var userLibraryRoot: URL?
    public var packRoots: [URL]
    public var fileExistence: any FileExistenceChecking

    public init(
        projectFolder: URL? = nil,
        userLibraryRoot: URL? = ProjectLayout.defaultUserLibraryRoot,
        packRoots: [URL] = ProjectLayout.defaultPackRoots,
        fileExistence: any FileExistenceChecking = FileManagerExistenceChecker()
    ) {
        self.projectFolder = projectFolder
        self.userLibraryRoot = userLibraryRoot
        self.packRoots = packRoots
        self.fileExistence = fileExistence
    }

    /// Only the samples that resolved. The protocol allows missing ones to be left out, and both
    /// callers (unused-file detection, archive collect) want files that exist.
    public func referencedSampleURLs(forSetAt url: URL) throws -> [URL] {
        try resolution(forSetAt: url).samples
            .compactMap(\.resolvedPath)
            .map { URL(fileURLWithPath: $0) }
    }

    /// The full classification, including the missing samples Shelf warns about.
    public func resolution(forSetAt url: URL) throws -> ALSSampleResolution {
        let document = try ALSParser.parse(fileURL: url)
        return resolver(forSetAt: url).resolve(document)
    }

    public func resolver(forSetAt url: URL) -> ALSSampleResolver {
        ALSSampleResolver(roots: roots(forSetAt: url), fileExistence: fileExistence)
    }

    public func roots(forSetAt url: URL) -> ALSSampleRoots {
        ALSSampleRoots(
            projectFolder: projectFolder ?? ProjectLayout.projectFolder(forSetAt: url),
            userLibrary: userLibraryRoot,
            packRoots: packRoots)
    }
}
