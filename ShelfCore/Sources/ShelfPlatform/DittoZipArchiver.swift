import Foundation
import ShelfCore

public enum DittoZipError: Error, Equatable, Sendable, CustomStringConvertible {
    case toolMissing(path: String)
    case failed(command: String, status: Int32, output: String)
    case sourceMissing(path: String)
    case nothingWritten(path: String)

    public var description: String {
        switch self {
        case .toolMissing(let path):
            "\(path) is not on this Mac, so Shelf cannot make a zip"
        case .failed(let command, let status, let output):
            "\(command) exited \(status): \(output)"
        case .sourceMissing(let path):
            "There is nothing at \(path) to put in a zip"
        case .nothingWritten(let path):
            "The zip at \(path) was not written"
        }
    }
}

/// The real `ZipArchiving`, built on `ditto` (DESIGN.md §6.3: "use `ditto`-compatible zip, keeping
/// macOS metadata sensibly").
///
/// This lives in `ShelfPlatform` rather than `ShelfCore` for the usual reason: Foundation has no
/// zip writer, so the only portable options were to hand-roll one or to shell out, and shelling
/// out to a Darwin tool is not portable. `ShelfCore` depends on the `ZipArchiving` idea; this is
/// the one implementation of it.
///
/// **Why `ditto` and not `zip`.** `ditto -c -k` writes a PKZip archive that Archive Utility,
/// Finder and every other unzip understand, and unlike `/usr/bin/zip` it is the tool macOS itself
/// uses, so resource forks and extended attributes are handled the way the rest of the system
/// expects rather than silently dropped.
public struct DittoZipArchiver: ZipArchiving {
    /// `/usr/bin/ditto` ships with macOS. Injectable so a test can point at a stub.
    public let dittoPath: String
    /// `--sequesterRsrc` puts resource forks and extended attributes in a `__MACOSX` sidecar
    /// inside the zip rather than inline, which is what keeps the archive readable on a Mac that
    /// does not care about them and on anything that is not a Mac at all.
    public let sequestersResourceForks: Bool

    public init(dittoPath: String = "/usr/bin/ditto", sequestersResourceForks: Bool = true) {
        self.dittoPath = dittoPath
        self.sequestersResourceForks = sequestersResourceForks
    }

    // MARK: - Writing

    public func makeZip(of folder: URL, at zipFile: URL) throws -> ZipArchiveResult {
        let fileManager = FileManager()
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw DittoZipError.sourceMissing(path: folder.path)
        }
        try fileManager.createDirectory(
            at: zipFile.deletingLastPathComponent(), withIntermediateDirectories: true)

        // `--keepParent` is what makes the project folder the single top-level entry, so unzipping
        // gives you `Night Bus Home/` rather than its contents strewn across the Downloads folder.
        var arguments = ["-c", "-k", "--keepParent"]
        if sequestersResourceForks { arguments.append("--sequesterRsrc") }
        arguments.append(contentsOf: [folder.path, zipFile.path])
        try run(arguments)

        guard fileManager.fileExists(atPath: zipFile.path) else {
            throw DittoZipError.nothingWritten(path: zipFile.path)
        }
        let size = (try fileManager.attributesOfItem(atPath: zipFile.path)[.size] as? NSNumber)?
            .int64Value ?? 0
        // Hashed here rather than by the caller: this is the one moment the bytes are known to be
        // final, and §6.4 checks every later copy against this value.
        return ZipArchiveResult(
            zipFile: zipFile,
            size: size,
            sha256: try FileHash.sha256Hex(contentsOf: zipFile))
    }

    // MARK: - Reading back

    @discardableResult
    public func extract(_ zipFile: URL, into folder: URL) throws -> ZipExtraction {
        let fileManager = FileManager()
        guard fileManager.fileExists(atPath: zipFile.path) else {
            throw DittoZipError.sourceMissing(path: zipFile.path)
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try run(["-x", "-k", zipFile.path, folder.path])
        return try count(folder)
    }

    /// Walks what came out, so a verification can say how much rather than just "it worked".
    ///
    /// `__MACOSX` is left out of both the count and the top-level entries: it is the sidecar
    /// `--sequesterRsrc` creates, not something the archive is *for*, and counting it would make
    /// "exactly one top-level entry" false for every archive Shelf writes.
    private func count(_ folder: URL) throws -> ZipExtraction {
        let fileManager = FileManager()
        var files = 0
        var bytes: Int64 = 0

        let topLevel = try fileManager.contentsOfDirectory(atPath: folder.path)
            .filter { $0 != "__MACOSX" && $0 != ".DS_Store" }
            .sorted()

        if let walker = fileManager.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            while let url = walker.nextObject() as? URL {
                if url.pathComponents.contains("__MACOSX") { continue }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values?.isRegularFile == true else { continue }
                files += 1
                bytes += Int64(values?.fileSize ?? 0)
            }
        }
        return ZipExtraction(
            folder: folder,
            fileCount: files,
            bytesExtracted: bytes,
            topLevelEntries: topLevel)
    }

    // MARK: - Running it

    private func run(_ arguments: [String]) throws {
        guard FileManager().isExecutableFile(atPath: dittoPath) else {
            throw DittoZipError.toolMissing(path: dittoPath)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: dittoPath)
        process.arguments = arguments

        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = Pipe()

        try process.run()
        // Read before waiting: ditto writes progress to stderr, and a full pipe buffer would
        // deadlock a large archive against a process that never gets to exit.
        let output = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw DittoZipError.failed(
                command: ([dittoPath] + arguments).joined(separator: " "),
                status: process.terminationStatus,
                output: String(decoding: output, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
