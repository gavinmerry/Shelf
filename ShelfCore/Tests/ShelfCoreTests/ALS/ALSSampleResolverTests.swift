import Foundation
import ShelfTestSupport
import Testing

import ShelfCore

@Suite("Sample resolution")
struct ALSSampleResolverTests {
    private func fakeUserLibrary() throws -> URL {
        try makeTemporaryDirectory("user-library")
    }

    @Test("Five present in the project, five missing, with injected roots and probe")
    func currentSetFivePresentFiveMissing() throws {
        let document = try ALSFixtures.parseCurrentSet()
        let userLibrary = try fakeUserLibrary()
        defer { try? FileManager.default.removeItem(at: userLibrary) }

        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: ALSFixtures.projectFolder, userLibrary: userLibrary),
            fileExistence: RootScopedExistenceChecker([ALSFixtures.projectFolder, userLibrary])
        )
        let resolution = resolver.resolve(document)

        #expect(resolution.referenceCount == 12)
        #expect(resolution.uniqueCount == 10)
        #expect(resolution.samples(in: .inProject).count == 5)
        #expect(resolution.missingCount == 5)
        #expect(resolution.samples(in: .library).isEmpty)
        #expect(resolution.samples(in: .corePackOrLibrary).isEmpty)

        // The in-project five all resolve under the fixture folder, never to the
        // original project tree the absolute Path points at.
        for sample in resolution.samples(in: .inProject) {
            let path = try #require(sample.resolvedPath)
            #expect(path.hasPrefix(ALSFixtures.projectFolder.path + "/"))
            #expect(sample.reference.relativePathType == 3)
        }
        #expect(resolution.missing.allSatisfy { $0.reference.relativePathType == 6 })
        #expect(resolution.missing.allSatisfy { $0.resolvedPath == nil })

        // One Splice file is referenced three times and collapses to a single entry.
        let referenceCounts = resolution.missing.map(\.referenceCount).sorted()
        #expect(referenceCounts == [1, 1, 1, 1, 3])
    }

    @Test("Injecting only the roots hides every missing sample")
    func injectingOnlyRootsIsNotEnough() throws {
        let document = try ALSFixtures.parseCurrentSet()
        let userLibrary = try fakeUserLibrary()
        defer { try? FileManager.default.removeItem(at: userLibrary) }

        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: ALSFixtures.projectFolder, userLibrary: userLibrary),
            fileExistence: EverythingExistsChecker()
        )
        let resolution = resolver.resolve(document)
        // This is the trap the real probe injection exists to avoid: with a permissive
        // existence check the expected five missing samples disappear.
        #expect(resolution.missingCount == 0)
        #expect(resolution.samples(in: .inProject).count == 5)
    }

    @Test("A populated User Library resolves the Splice samples as library files")
    func populatedUserLibraryResolvesSpliceSamples() throws {
        let document = try ALSFixtures.parseCurrentSet()
        let userLibrary = try fakeUserLibrary()
        defer { try? FileManager.default.removeItem(at: userLibrary) }

        for reference in document.sampleRefs where reference.relativePathType == 6 {
            let relative = try #require(reference.relativePath)
            let destination = userLibrary.appendingPathComponent(relative)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: destination)
        }

        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: ALSFixtures.projectFolder, userLibrary: userLibrary),
            fileExistence: RootScopedExistenceChecker([ALSFixtures.projectFolder, userLibrary])
        )
        let resolution = resolver.resolve(document)

        #expect(resolution.uniqueCount == 10)
        #expect(resolution.missingCount == 0)
        #expect(resolution.samples(in: .inProject).count == 5)
        #expect(resolution.samples(in: .library).count == 5)
        #expect(resolution.samples(in: .library).allSatisfy {
            ($0.resolvedPath ?? "").hasPrefix(userLibrary.path + "/")
        })
    }

    @Test("Project-relative resolution wins over the absolute Path for type 3")
    func projectRelativeBeatsAbsolutePath() throws {
        let projectFolder = try makeTemporaryDirectory("project")
        let originalTree = try makeTemporaryDirectory("original")
        defer {
            try? FileManager.default.removeItem(at: projectFolder)
            try? FileManager.default.removeItem(at: originalTree)
        }

        let relative = "Samples/Processed/Crop/kick.wav"
        let inProject = projectFolder.appendingPathComponent(relative)
        let inOriginalTree = originalTree.appendingPathComponent(relative)
        for url in [inProject, inOriginalTree] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: url)
        }

        let reference = ALSSampleRef(
            relativePathType: 3,
            relativePath: relative,
            path: inOriginalTree.path,
            type: 2
        )
        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: projectFolder),
            fileExistence: RootScopedExistenceChecker([projectFolder, originalTree])
        )
        let resolution = resolver.resolve([reference])

        #expect(resolution.samples.count == 1)
        #expect(resolution.samples[0].resolvedPath == inProject.standardizedFileURL.path)
        #expect(resolution.samples[0].location == .inProject)
        #expect(resolution.samples[0].candidatePaths == [
            inProject.standardizedFileURL.path,
            inOriginalTree.standardizedFileURL.path,
        ])
    }

    @Test("The absolute Path is the last resort")
    func absolutePathIsLast() throws {
        let reference = ALSSampleRef(
            relativePathType: 3,
            relativePath: "Samples/Processed/Crop/kick.wav",
            path: "/somewhere/else/kick.wav",
            type: 2
        )
        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: URL(fileURLWithPath: "/does/not/exist")),
            fileExistence: StubExistenceChecker(["/somewhere/else/kick.wav"])
        )
        let resolution = resolver.resolve([reference])
        #expect(resolution.samples[0].resolvedPath == "/somewhere/else/kick.wav")
        #expect(resolution.samples[0].location == .library)
    }

    @Test("Non-sample FileRefs are neither samples nor missing")
    func nonSampleFileRefsAreIgnored() throws {
        let document = try ALSFixtures.parseCurrentSet()
        let userLibrary = try fakeUserLibrary()
        defer { try? FileManager.default.removeItem(at: userLibrary) }

        // Seven of the ten preset paths do not exist; counting them would produce
        // seven false "missing sample" warnings.
        #expect(document.nonSampleFileRefCount == 10)

        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: ALSFixtures.projectFolder, userLibrary: userLibrary),
            fileExistence: RootScopedExistenceChecker([ALSFixtures.projectFolder, userLibrary])
        )
        let resolution = resolver.resolve(document)

        #expect(resolution.uniqueCount == 10)
        #expect(resolution.missingCount == 5)
        let allPaths = resolution.samples.flatMap(\.candidatePaths)
            + resolution.samples.compactMap(\.resolvedPath)
        #expect(allPaths.allSatisfy { !$0.contains("/Users/nsh/") })
        #expect(allPaths.allSatisfy { !$0.hasSuffix(".adv") })
        #expect(allPaths.allSatisfy { !$0.hasSuffix(".aupreset") })
        #expect(allPaths.allSatisfy { !$0.contains("Ableton Live 12 Suite.app") })
    }

    @Test("All four backups resolve against the fixture folder")
    func backupsResolve() throws {
        let userLibrary = try fakeUserLibrary()
        defer { try? FileManager.default.removeItem(at: userLibrary) }

        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: ALSFixtures.projectFolder, userLibrary: userLibrary),
            fileExistence: RootScopedExistenceChecker([ALSFixtures.projectFolder, userLibrary])
        )

        // The two 12.4.6 backups reference 11 unique files: the unused stem-separated
        // vocal, which is in the repo, plus ten Splice files which are not.
        for name in ALSFixtures.backupNames.prefix(2) {
            let document = try ALSParser.parse(fileURL: ALSFixtures.backup(name))
            let resolution = resolver.resolve(document)
            #expect(resolution.referenceCount == 11, "\(name)")
            #expect(resolution.uniqueCount == 11, "\(name)")
            #expect(resolution.samples(in: .inProject).count == 1, "\(name)")
            #expect(resolution.missingCount == 10, "\(name)")
            let present = try #require(resolution.samples(in: .inProject).first)
            #expect(present.reference.relativePath?.hasPrefix("Samples/Processed/Stems/") == true, "\(name)")
        }

        // The two 12.4.17 backups match the current set.
        for name in ALSFixtures.backupNames.suffix(2) {
            let document = try ALSParser.parse(fileURL: ALSFixtures.backup(name))
            let resolution = resolver.resolve(document)
            #expect(resolution.referenceCount == 12, "\(name)")
            #expect(resolution.uniqueCount == 10, "\(name)")
            #expect(resolution.samples(in: .inProject).count == 5, "\(name)")
            #expect(resolution.missingCount == 5, "\(name)")
        }
    }

    @Test("A Live Pack sample is classified as Core Library / Pack")
    func livePackClassification() throws {
        let reference = ALSSampleRef(
            relativePathType: 5,
            relativePath: "Samples/Kick.wav",
            path: "/Users/someone/Music/Ableton/Factory Packs/Core Library/Samples/Kick.wav",
            type: 2,
            livePackName: "Core Library",
            livePackId: "www.ableton.com/0"
        )
        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: URL(fileURLWithPath: "/project")),
            fileExistence: StubExistenceChecker([
                "/Users/someone/Music/Ableton/Factory Packs/Core Library/Samples/Kick.wav",
            ])
        )
        let resolution = resolver.resolve([reference])
        #expect(resolution.samples[0].location == .corePackOrLibrary)
        #expect(resolution.missingCount == 0)
    }

    @Test("A sample under an injected pack root is classified as Core Library / Pack")
    func packRootClassification() throws {
        let reference = ALSSampleRef(relativePathType: 0, path: "/Packs/Drums/Kick.wav", type: 2)
        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(
                projectFolder: URL(fileURLWithPath: "/project"),
                packRoots: [URL(fileURLWithPath: "/Packs")]
            ),
            fileExistence: StubExistenceChecker(["/Packs/Drums/Kick.wav"])
        )
        #expect(resolver.resolve([reference]).samples[0].location == .corePackOrLibrary)
    }

    @Test("Identical references de-duplicate by resolved path")
    func deduplicatesByResolvedPath() throws {
        let reference = ALSSampleRef(
            relativePathType: 6,
            relativePath: "Samples/Splice/loop.wav",
            path: "/library/Samples/Splice/loop.wav",
            type: 2
        )
        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(
                projectFolder: URL(fileURLWithPath: "/project"),
                userLibrary: URL(fileURLWithPath: "/library")
            ),
            fileExistence: StubExistenceChecker(["/library/Samples/Splice/loop.wav"])
        )
        let resolution = resolver.resolve([reference, reference, reference])
        #expect(resolution.referenceCount == 3)
        #expect(resolution.uniqueCount == 1)
        #expect(resolution.samples[0].referenceCount == 3)
    }

    @Test("Missing references de-duplicate too, and only missing is a warning")
    func deduplicatesMissingReferences() throws {
        let missing = ALSSampleRef(
            relativePathType: 6,
            relativePath: "Samples/Splice/gone.wav",
            path: "/library/Samples/Splice/gone.wav",
            type: 2
        )
        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(
                projectFolder: URL(fileURLWithPath: "/project"),
                userLibrary: URL(fileURLWithPath: "/library")
            ),
            fileExistence: StubExistenceChecker([String]())
        )
        let resolution = resolver.resolve([missing, missing])
        #expect(resolution.uniqueCount == 1)
        #expect(resolution.missingCount == 1)
        #expect(resolution.samples[0].referenceCount == 2)
        #expect(resolution.samples[0].isMissing)
        #expect(resolution.samples[0].displayPath == "/library/Samples/Splice/gone.wav")
        #expect(resolution.samples[0].fileName == "gone.wav")
    }

    @Test("A reference with no usable path at all is unspecified, not missing")
    func emptyReference() throws {
        let resolver = ALSSampleResolver(
            roots: ALSSampleRoots(projectFolder: URL(fileURLWithPath: "/project")),
            fileExistence: EverythingExistsChecker()
        )
        let resolution = resolver.resolve([ALSSampleRef()])
        #expect(resolution.samples[0].candidatePaths.isEmpty)
        #expect(resolution.samples[0].location == .unspecified)
        #expect(resolution.samples[0].isMissing == false)
    }
}
