import Foundation
import GRDB

/// The cached analysis of one bounce (DESIGN.md §4.9), as stored on the `bounce` row.
///
/// `hash` is the SHA-256 of the audio file the numbers were measured from, so a bounce that has
/// been re-exported is never shown with the old file's loudness. The loudness fields are optional
/// because ``LoudnessResult`` reports `-infinity` for a file that never passed the gate.
public struct StoredBounceAnalysis: Sendable, Equatable {
    public var hash: String
    public var duration: Double
    public var sampleRate: Double
    public var lufsI: Double?
    public var lufsStMax: Double?
    public var truePeak: Double?
    public var lra: Double?
    public var correlation: Double?
    public var peaksPath: String

    public init(
        hash: String,
        duration: Double,
        sampleRate: Double,
        lufsI: Double? = nil,
        lufsStMax: Double? = nil,
        truePeak: Double? = nil,
        lra: Double? = nil,
        correlation: Double? = nil,
        peaksPath: String
    ) {
        self.hash = hash
        self.duration = duration
        self.sampleRate = sampleRate
        self.lufsI = lufsI
        self.lufsStMax = lufsStMax
        self.truePeak = truePeak
        self.lra = lra
        self.correlation = correlation
        self.peaksPath = peaksPath
    }

    /// Builds a row from a finished analysis, dropping the `-infinity` a silent or very short file
    /// produces so the database holds NULL rather than a number no UI could format.
    public init(
        hash: String,
        peaksPath: String,
        sampleRate: Double,
        loudness: LoudnessResult
    ) {
        self.init(
            hash: hash,
            duration: loudness.durationSeconds,
            sampleRate: sampleRate,
            lufsI: Self.finite(loudness.integratedLUFS),
            lufsStMax: Self.finite(loudness.shortTermMaxLUFS),
            truePeak: Self.finite(loudness.truePeakDBTP),
            lra: Self.finite(loudness.loudnessRange),
            correlation: Self.finite(loudness.correlation),
            peaksPath: peaksPath)
    }

    private static func finite(_ value: Double) -> Double? {
        value.isFinite ? value : nil
    }
}

extension LibraryStore {
    /// Where waveform peaks are cached: beside the database, never inside a project folder
    /// (DESIGN.md §2 and principle 2). Injected with the database path, so tests get their own.
    public var peaksDirectory: URL {
        database.fileURL
            .deletingLastPathComponent()
            .appendingPathComponent("peaks", isDirectory: true)
    }

    /// Peaks are named from the audio's hash, so two copies of the same bounce share one file.
    public func peaksFileURL(hash: String) throws -> URL {
        let name = hash.lowercased()
        guard (16...128).contains(name.count),
              name.allSatisfy({ $0.isASCII && $0.isHexDigit })
        else {
            throw ShelfStoreError.invalidPeaksHash(hash)
        }
        return peaksDirectory.appendingPathComponent(
            "\(name).\(WaveformPeaksFile.fileExtension)",
            isDirectory: false)
    }

    /// Writes the envelope into the peaks folder and returns the path to store on the bounce row.
    @discardableResult
    public func writePeaks(_ peaks: WaveformPeaks, hash: String) throws -> String {
        let url = try peaksFileURL(hash: hash)
        try WaveformPeaksFile.write(peaks, to: url)
        return url.path
    }

    public func saveBounceAnalysis(_ analysis: StoredBounceAnalysis, bounceID: Int64) async throws {
        try await pool.write { db in
            try db.execute(
                sql: """
                    UPDATE bounce SET
                        hash = ?, duration = ?, sample_rate = ?, lufs_i = ?, lufs_st_max = ?,
                        true_peak = ?, lra = ?, correlation = ?, peaks_path = ?
                    WHERE id = ?
                    """,
                arguments: [
                    analysis.hash,
                    analysis.duration,
                    analysis.sampleRate,
                    analysis.lufsI,
                    analysis.lufsStMax,
                    analysis.truePeak,
                    analysis.lra,
                    analysis.correlation,
                    analysis.peaksPath,
                    bounceID,
                ])
            guard db.changesCount > 0 else {
                throw ShelfStoreError.unknownBounce(id: bounceID)
            }
        }
    }

    /// The bounce row for a file on disk. The player knows a URL and nothing else, so this is how
    /// it reaches a stored analysis without having to know which project the file belongs to.
    public func bounce(path: String) async throws -> BounceRecord? {
        try await pool.read { db in
            try BounceRecord.filter(Column("path") == path).fetchOne(db)
        }
    }

    public func bounceAnalysis(bounceID: Int64) async throws -> StoredBounceAnalysis? {
        let bounce = try await pool.read { db in try BounceRecord.fetchOne(db, key: bounceID) }
        guard let bounce else { return nil }
        return Self.analysis(of: bounce)
    }

    static func analysis(of bounce: BounceRecord) -> StoredBounceAnalysis? {
        guard let hash = bounce.hash,
              let duration = bounce.duration,
              let sampleRate = bounce.sampleRate,
              let peaksPath = bounce.peaksPath
        else { return nil }
        return StoredBounceAnalysis(
            hash: hash,
            duration: duration,
            sampleRate: sampleRate,
            lufsI: bounce.lufsI,
            lufsStMax: bounce.lufsStMax,
            truePeak: bounce.truePeak,
            lra: bounce.lra,
            correlation: bounce.correlation,
            peaksPath: peaksPath)
    }

    /// The cached envelope for a bounce, or `nil` when it has none or the file has been pruned.
    /// Throws only when a peaks file exists but cannot be read, which is a bug worth surfacing.
    public func peaks(forBounceID bounceID: Int64) async throws -> WaveformPeaks? {
        let path = try await pool.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT peaks_path FROM bounce WHERE id = ?",
                arguments: [bounceID])
        }
        guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
        return try WaveformPeaksFile.read(URL(fileURLWithPath: path))
    }

    /// Bounces whose stored hash, size or modification time no longer match the file on disk, or
    /// that have no analysis at all. This is the work queue for the background analyser.
    ///
    /// Size and modification time are compared first and the file is only hashed when one of them
    /// moved: hashing all 54 bounces on every launch would replace one performance problem with
    /// another. A file whose fingerprint moved but whose hash still matches was only touched or
    /// copied, so its row is re-stamped and it is not analysed again.
    public func bouncesNeedingAnalysis() async throws -> [BounceRecord] {
        let bounces = try await pool.read { db in
            try BounceRecord.fetchAll(
                db, sql: "SELECT * FROM bounce ORDER BY project_id, path")
        }

        let fileManager = FileManager.default
        var needing: [BounceRecord] = []
        var restamps: [Restamp] = []

        for bounce in bounces {
            guard let id = bounce.id else { continue }
            // A bounce whose file has gone cannot be analysed; the next scan removes the row.
            guard let fingerprint = Self.fingerprint(ofFileAt: bounce.path, fileManager) else {
                continue
            }
            guard let analysis = Self.analysis(of: bounce),
                  fileManager.fileExists(atPath: analysis.peaksPath)
            else {
                needing.append(bounce)
                continue
            }
            if bounce.size == fingerprint.size,
               abs(bounce.mtime - fingerprint.mtime) < Self.mtimeTolerance {
                continue
            }
            let hash = try? FileHash.sha256Hex(contentsOf: URL(fileURLWithPath: bounce.path))
            if let hash, hash == analysis.hash {
                restamps.append(
                    Restamp(id: id, size: fingerprint.size, mtime: fingerprint.mtime))
            } else {
                needing.append(bounce)
            }
        }

        if !restamps.isEmpty {
            let stamps = restamps
            try await pool.write { db in
                let statement = try db.makeStatement(
                    sql: "UPDATE bounce SET size = ?, mtime = ? WHERE id = ?")
                for stamp in stamps {
                    try statement.execute(arguments: [stamp.size, stamp.mtime, stamp.id])
                }
            }
        }
        return needing
    }

    /// Deletes peaks files no bounce row points at any more. Files written in the last
    /// `olderThan` seconds are left alone so a prune cannot race an analysis that has written its
    /// peaks but not yet saved the row.
    @discardableResult
    public func prunePeaks(olderThan age: TimeInterval = 3600) async throws -> [String] {
        let referenced = try await pool.read { db in
            Set(try String.fetchAll(
                db, sql: "SELECT peaks_path FROM bounce WHERE peaks_path IS NOT NULL"))
        }
        let keep = Set(referenced.map { URL(fileURLWithPath: $0).lastPathComponent })

        let fileManager = FileManager.default
        let directory = peaksDirectory
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else {
            return []
        }
        let cutoff = Date().addingTimeInterval(-age)
        var removed: [String] = []
        for name in names.sorted()
        where name.hasSuffix(".\(WaveformPeaksFile.fileExtension)") && !keep.contains(name) {
            let url = directory.appendingPathComponent(name, isDirectory: false)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            guard let modified, modified < cutoff else { continue }
            if (try? fileManager.removeItem(at: url)) != nil {
                removed.append(url.path)
            }
        }
        return removed
    }

    /// The indexer uses the same tolerance when deciding a bounce is unchanged.
    static let mtimeTolerance = 0.000_001

    struct Restamp: Sendable {
        var id: Int64
        var size: Int64
        var mtime: Double
    }

    static func fingerprint(
        ofFileAt path: String,
        _ fileManager: FileManager
    ) -> (size: Int64, mtime: Double)? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: path),
              (attributes[.type] as? FileAttributeType) != .typeDirectory
        else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let mtime = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return (size, mtime)
    }
}
