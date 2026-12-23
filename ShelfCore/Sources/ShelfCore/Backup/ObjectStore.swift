import Foundation

public enum ObjectStoreError: Error, Equatable, Sendable {
    /// The bytes that landed did not hash to what was promised. The object is not kept.
    case verificationFailed(expected: String, actual: String)
    case notASHA256(String)
    case objectMissing(sha256: String)
    case sourceUnreadable(path: String)
}

/// What one `put` did, so a run can report "+38 MB new" without re-statting (DESIGN.md §3.3).
public struct ObjectPutResult: Equatable, Sendable {
    public var sha256: String
    public var size: Int64
    /// False when the object was already in the store — the dedup that makes 40 snapshots of a
    /// project cost little more than one (DESIGN.md §3.3).
    public var wrote: Bool
}

/// The content-addressed store at `<destination>/Shelf Backups/objects/ab/<sha256>` (DESIGN.md §5).
///
/// Two rules carry the whole design:
///
/// 1. **Write to a temp file, then rename.** A rename is atomic within a volume, so a torn or
///    interrupted write can never be mistaken for a complete object by a later run.
/// 2. **Read the bytes back and hash them before the rename counts** (principle 4, "verify, don't
///    assume"). This is the only check that a volume which accepted the write actually kept it.
///
/// `copyBytes` exists so rule 2 can be tested. A closed write path gives a test no way to corrupt
/// the bytes in flight, which would leave the verification step decoration — delete it and every
/// test still passes. Injecting the copier makes "a flipped byte is caught" a real assertion.
public struct ObjectStore: Sendable {
    public typealias Copier = @Sendable (_ source: URL, _ destination: URL) throws -> Int64

    public let destination: URL
    private let copyBytes: Copier

    public init(
        destination: URL,
        copyBytes: @escaping Copier = ObjectStore.streamCopy
    ) {
        self.destination = destination
        self.copyBytes = copyBytes
    }

    // `FileManager` is not `Sendable`, and this package builds in Swift 6 language mode, so one is
    // made per call rather than stored — the same thing `ProjectScanner` and `ProjectLayout` do.
    private var fileManager: FileManager { FileManager() }

    public var objectsFolder: URL { DestinationLayout.objectsFolder(in: destination) }

    public func objectFile(for sha256: String) throws -> URL {
        guard let url = DestinationLayout.objectFile(forSHA256: sha256, in: destination) else {
            throw ObjectStoreError.notASHA256(sha256)
        }
        return url
    }

    public func contains(_ sha256: String) throws -> Bool {
        fileManager.fileExists(atPath: try objectFile(for: sha256).path)
    }

    /// Copies `source` into the store under `expecting`.
    ///
    /// The caller has already hashed the file — the snapshot engine needs the hash for the
    /// manifest anyway — so this verifies rather than discovers.
    @discardableResult
    public func put(contentsOf source: URL, expecting sha256: String) throws -> ObjectPutResult {
        let target = try objectFile(for: sha256)
        if fileManager.fileExists(atPath: target.path) {
            let size = (try? fileManager.attributesOfItem(atPath: target.path)[.size] as? NSNumber)??
                .int64Value ?? 0
            return ObjectPutResult(sha256: sha256, size: size, wrote: false)
        }

        try fileManager.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true)

        // The temp file is a sibling of the final name so the rename stays within the volume.
        let temporary = target.deletingLastPathComponent()
            .appendingPathComponent(".\(sha256).\(UUID().uuidString).tmp", isDirectory: false)
        var written: Int64 = 0
        do {
            written = try copyBytes(source, temporary)
            let landed = try FileHash.sha256Hex(contentsOf: temporary)
            guard landed == sha256 else {
                throw ObjectStoreError.verificationFailed(expected: sha256, actual: landed)
            }
            // Another run may have put the same object there while this one was copying. Its
            // bytes hash to the same value by construction, so keeping either is correct.
            if fileManager.fileExists(atPath: target.path) {
                try? fileManager.removeItem(at: temporary)
                return ObjectPutResult(sha256: sha256, size: written, wrote: false)
            }
            try fileManager.moveItem(at: temporary, to: target)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        return ObjectPutResult(sha256: sha256, size: written, wrote: true)
    }

    /// Copies an object back out, verifying it on the way (principle 4). Used by restore.
    public func copyOut(sha256: String, to target: URL) throws {
        let source = try objectFile(for: sha256)
        guard fileManager.fileExists(atPath: source.path) else {
            throw ObjectStoreError.objectMissing(sha256: sha256)
        }
        let actual = try FileHash.sha256Hex(contentsOf: source)
        guard actual == sha256 else {
            throw ObjectStoreError.verificationFailed(expected: sha256, actual: actual)
        }
        try fileManager.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        _ = try copyBytes(source, target)
    }

    /// Re-hashes an object already in the store. A truncated object from an earlier build, bit rot
    /// or a half-synced cloud file is otherwise trusted forever.
    public func verify(sha256: String) throws -> Bool {
        let url = try objectFile(for: sha256)
        guard fileManager.fileExists(atPath: url.path) else {
            throw ObjectStoreError.objectMissing(sha256: sha256)
        }
        return try FileHash.sha256Hex(contentsOf: url) == sha256
    }

    /// Every object in the store, as hex digests. Shard directories that are not two hex
    /// characters, and files that are not named like a digest, are ignored — the pruner must not
    /// trip over a `.DS_Store` a Finder window left behind.
    public func allObjects() throws -> Set<String> {
        var found: Set<String> = []
        guard let shards = try? fileManager.contentsOfDirectory(atPath: objectsFolder.path) else {
            return found
        }
        for shard in shards where shard.count == 2 {
            let shardURL = objectsFolder.appendingPathComponent(shard, isDirectory: true)
            guard let names = try? fileManager.contentsOfDirectory(atPath: shardURL.path) else { continue }
            for name in names where DestinationLayout.isSHA256Hex(name) && name.hasPrefix(shard) {
                found.insert(name)
            }
        }
        return found
    }

    public func remove(sha256: String) throws {
        let url = try objectFile(for: sha256)
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    /// The default copier: streamed in chunks so an 800 MB wav is never held in memory, and
    /// portable (no `copyfile(3)`, which would pull Darwin into this target).
    public static let streamCopy: Copier = { source, destination in
        guard let input = InputStream(url: source) else {
            throw ObjectStoreError.sourceUnreadable(path: source.path)
        }
        guard let output = OutputStream(url: destination, append: false) else {
            throw ObjectStoreError.sourceUnreadable(path: destination.path)
        }
        input.open()
        output.open()
        defer {
            input.close()
            output.close()
        }

        var total: Int64 = 0
        let capacity = FileHash.defaultChunkSize
        var buffer = [UInt8](repeating: 0, count: capacity)
        while true {
            let read = input.read(&buffer, maxLength: capacity)
            if read < 0 { throw ObjectStoreError.sourceUnreadable(path: source.path) }
            if read == 0 { break }
            var offset = 0
            while offset < read {
                let written = buffer.withUnsafeBufferPointer { pointer -> Int in
                    output.write(pointer.baseAddress! + offset, maxLength: read - offset)
                }
                if written <= 0 { throw ObjectStoreError.sourceUnreadable(path: destination.path) }
                offset += written
            }
            total += Int64(read)
        }
        return total
    }
}
