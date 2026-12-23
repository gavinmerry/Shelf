import Foundation
import ShelfCore
import Testing
@testable import ShelfPlatform

@Suite("Making and reading back a zip")
struct DittoZipArchiverTests {
    private func withScratch<T>(_ body: (URL) throws -> T) throws -> T {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("shelf-ditto-\(UUID().uuidString)", isDirectory: true)
        try FileManager().createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager().removeItem(at: root) }
        return try body(root)
    }

    /// A project folder shaped like a real one, including a space in the name and a nested folder.
    @discardableResult
    private func makeProject(in root: URL, named name: String = "Night Bus Home") throws -> URL {
        let project = root.appendingPathComponent(name, isDirectory: true)
        let fileManager = FileManager()
        try fileManager.createDirectory(
            at: project.appendingPathComponent("Samples/Collected", isDirectory: true),
            withIntermediateDirectories: true)
        try fileManager.createDirectory(
            at: project.appendingPathComponent("Ableton Project Info", isDirectory: true),
            withIntermediateDirectories: true)
        try Data("<Ableton/>".utf8).write(to: project.appendingPathComponent("\(name).als"))
        try Data("audio".utf8).write(
            to: project.appendingPathComponent("Samples/Collected/loop one.wav"))
        return project
    }

    @Test func aFolderRoundTripsThroughAZip() throws {
        try withScratch { root in
            let project = try makeProject(in: root)
            let zipFile = root.appendingPathComponent("out/Night Bus Home (archived 2026-12-23).zip")
            let archiver = DittoZipArchiver()

            let made = try archiver.makeZip(of: project, at: zipFile)
            #expect(made.size > 0)
            #expect(DestinationLayout.isSHA256Hex(made.sha256))
            #expect(made.sha256 == (try FileHash.sha256Hex(contentsOf: zipFile)))

            let out = root.appendingPathComponent("extracted", isDirectory: true)
            let extraction = try archiver.extract(zipFile, into: out)

            #expect(extraction.fileCount == 2)
            #expect(extraction.bytesExtracted > 0)
            let restored = out.appendingPathComponent("Night Bus Home/Samples/Collected/loop one.wav")
            #expect(try Data(contentsOf: restored) == Data("audio".utf8))
        }
    }

    /// `--keepParent`: unzipping must give you the project folder, not its contents strewn across
    /// whatever folder the user was in.
    @Test func theProjectFolderIsTheSingleTopLevelEntry() throws {
        try withScratch { root in
            let project = try makeProject(in: root)
            let zipFile = root.appendingPathComponent("a.zip")
            let archiver = DittoZipArchiver()
            try archiver.makeZip(of: project, at: zipFile)

            let extraction = try archiver.extract(
                zipFile, into: root.appendingPathComponent("out", isDirectory: true))
            #expect(extraction.topLevelEntries == ["Night Bus Home"])
        }
    }

    /// DESIGN.md §6.3 names the zip with spaces and brackets in it; the tool must cope.
    @Test func aNameWithSpacesAndPunctuationSurvives() throws {
        try withScratch { root in
            let project = try makeProject(in: root, named: "Mix (final) v2")
            let zipFile = root.appendingPathComponent("Mix (final) v2 (archived 2026-12-23).zip")
            let archiver = DittoZipArchiver()
            try archiver.makeZip(of: project, at: zipFile)

            let extraction = try archiver.extract(
                zipFile, into: root.appendingPathComponent("out", isDirectory: true))
            #expect(extraction.topLevelEntries == ["Mix (final) v2"])
        }
    }

    // MARK: - Verification (DESIGN.md §6.4)

    @Test func averifiedZipReadsBackIntact() throws {
        try withScratch { root in
            let project = try makeProject(in: root)
            let zipFile = root.appendingPathComponent("a.zip")
            let archiver = DittoZipArchiver()
            try archiver.makeZip(of: project, at: zipFile)

            let verification = try archiver.verify(zipFile, scratchRoot: root)
            #expect(verification.isIntact)
            #expect(verification.fileCount == 2)
        }
    }

    /// The whole point of §6.4's read-back. A truncated zip must not pass.
    ///
    /// Truncated to a small fixed prefix rather than to half, which is not a reliable corruption:
    /// `--sequesterRsrc` puts a `__MACOSX` section at the end of the archive, and on a machine
    /// whose files carry more extended attributes that section is large enough that dropping half
    /// the bytes removes only the sidecar. CI caught exactly that — the half-truncated zip still
    /// extracted both files and the test passed locally while failing there.
    @Test func aTruncatedZipFailsVerification() throws {
        try withScratch { root in
            let project = try makeProject(in: root)
            let zipFile = root.appendingPathComponent("a.zip")
            let archiver = DittoZipArchiver()
            try archiver.makeZip(of: project, at: zipFile)

            let whole = try Data(contentsOf: zipFile)
            #expect(whole.count > 100, "the fixture zip got smaller than the truncation point")
            try whole.prefix(100).write(to: zipFile)

            let verification = try archiver.verify(zipFile, scratchRoot: root)
            #expect(!verification.isIntact)
        }
    }

    @Test func rubbishThatIsNotAZipFailsVerification() throws {
        try withScratch { root in
            let zipFile = root.appendingPathComponent("not-a-zip.zip")
            try Data("this is just text".utf8).write(to: zipFile)
            let verification = try DittoZipArchiver().verify(zipFile, scratchRoot: root)
            #expect(!verification.isIntact)
        }
    }

    /// Verification must leave nothing behind: it runs on every copy to every destination.
    @Test func verifyingCleansUpAfterItself() throws {
        try withScratch { root in
            let project = try makeProject(in: root)
            let zipFile = root.appendingPathComponent("a.zip")
            let archiver = DittoZipArchiver()
            try archiver.makeZip(of: project, at: zipFile)
            let before = try FileManager().contentsOfDirectory(atPath: root.path).sorted()

            _ = try archiver.verify(zipFile, scratchRoot: root)

            #expect(try FileManager().contentsOfDirectory(atPath: root.path).sorted() == before)
        }
    }

    // MARK: - Failures

    @Test func zippingSomethingThatIsNotThereSaysSo() throws {
        try withScratch { root in
            let absent = root.appendingPathComponent("No Such Project", isDirectory: true)
            #expect(throws: DittoZipError.sourceMissing(path: absent.path)) {
                try DittoZipArchiver().makeZip(
                    of: absent, at: root.appendingPathComponent("a.zip"))
            }
        }
    }

    @Test func aMissingToolIsReportedRatherThanCrashing() throws {
        try withScratch { root in
            let project = try makeProject(in: root)
            let archiver = DittoZipArchiver(dittoPath: "/usr/bin/definitely-not-ditto")
            #expect(throws: DittoZipError.self) {
                try archiver.makeZip(of: project, at: root.appendingPathComponent("a.zip"))
            }
        }
    }

    /// An empty project folder is still a legal thing to archive, and must not look like a
    /// failure — but it must also not pass verification as if it held something.
    @Test func anEmptyFolderZipsAndIsReportedAsEmpty() throws {
        try withScratch { root in
            let empty = root.appendingPathComponent("Empty", isDirectory: true)
            try FileManager().createDirectory(at: empty, withIntermediateDirectories: true)
            let zipFile = root.appendingPathComponent("a.zip")
            let archiver = DittoZipArchiver()

            let made = try archiver.makeZip(of: empty, at: zipFile)
            #expect(made.size > 0)
            #expect(!(try archiver.verify(zipFile, scratchRoot: root)).isIntact)
        }
    }
}
