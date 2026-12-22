import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Bounce analysis cache")
struct BounceAnalysisStoreTests {
    /// A project folder of fake bounce files in a temp directory, plus the rows a scan would have
    /// written for them. Nothing here is real audio: these tests cover the cache, not the maths.
    struct Bench {
        var database: ShelfDatabase
        var folder: URL
        var projectID: Int64

        var store: LibraryStore { database.library }

        func fileURL(_ name: String) -> URL { folder.appendingPathComponent(name) }

        func bounce(named name: String) async throws -> BounceRecord {
            let path = fileURL(name).path
            let all = try await store.bounces(projectID: projectID)
            return try #require(all.first { $0.path == path })
        }

        func row(_ id: Int64) async throws -> BounceRecord {
            try await database.read { db in try BounceRecord.fetchOne(db, key: id) }!
        }
    }

    @discardableResult
    static func withBench<T>(
        files: [String: Data] = ["mix v3.wav": Data("the original mix".utf8)],
        _ body: @Sendable (Bench) async throws -> T
    ) async throws -> T {
        try await withTempDatabase { database in
            let folder = database.fileURL
                .deletingLastPathComponent()
                .appendingPathComponent("Projects/Night Bus Home", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            var bounces: [BounceRecord] = []
            for (name, contents) in files.sorted(by: { $0.key < $1.key }) {
                let url = folder.appendingPathComponent(name)
                try contents.write(to: url)
                let stamp = try Fixture.attributes(ofFileAt: url.path)
                bounces.append(BounceRecord(path: url.path, size: stamp.size, mtime: stamp.mtime))
            }

            let projectID = try await database.library.save(
                ProjectScanInput(
                    folderPath: folder.path,
                    displayName: "Night Bus Home",
                    bounces: bounces))
            return try await body(Bench(database: database, folder: folder, projectID: projectID))
        }
    }

    static func peaks(buckets: Int = 64) -> WaveformPeaks {
        var lows = [Float](repeating: 0, count: buckets)
        var highs = [Float](repeating: 0, count: buckets)
        for bucket in 0..<buckets {
            lows[bucket] = -Float(bucket) / Float(buckets)
            highs[bucket] = Float(bucket) / Float(buckets)
        }
        return WaveformPeaks(
            channelCount: 2,
            framesPerBucket: 1024,
            minimums: [lows, lows],
            maximums: [highs, highs])
    }

    static func analysis(hash: String, peaksPath: String) -> StoredBounceAnalysis {
        StoredBounceAnalysis(
            hash: hash,
            duration: 219.431,
            sampleRate: 44_100,
            lufsI: -8.42,
            lufsStMax: -6.13,
            truePeak: 0.37,
            lra: 4.9,
            correlation: 0.81,
            peaksPath: peaksPath)
    }

    /// Analyses a bounce the way the app's background pass will: hash, write peaks, save the row.
    @discardableResult
    static func analyse(_ bench: Bench, _ name: String) async throws -> StoredBounceAnalysis {
        let bounce = try await bench.bounce(named: name)
        let hash = try FileHash.sha256Hex(contentsOf: bench.fileURL(name))
        let path = try bench.store.writePeaks(Self.peaks(), hash: hash)
        let analysis = Self.analysis(hash: hash, peaksPath: path)
        try await bench.store.saveBounceAnalysis(analysis, bounceID: bounce.id!)
        return analysis
    }

    // MARK: - Round trip

    @Test func savingThenReadingAnAnalysisRoundTripsEveryField() async throws {
        try await Self.withBench { bench in
            let bounce = try await bench.bounce(named: "mix v3.wav")
            let saved = Self.analysis(hash: String(repeating: "a1b2", count: 16), peaksPath: "/p.peaks")
            try await bench.store.saveBounceAnalysis(saved, bounceID: bounce.id!)

            let read = try #require(try await bench.store.bounceAnalysis(bounceID: bounce.id!))
            #expect(read == saved)
            #expect(read.hash == saved.hash)
            #expect(read.duration == 219.431)
            #expect(read.sampleRate == 44_100)
            #expect(read.lufsI == -8.42)
            #expect(read.lufsStMax == -6.13)
            #expect(read.truePeak == 0.37)
            #expect(read.lra == 4.9)
            #expect(read.correlation == 0.81)
            #expect(read.peaksPath == "/p.peaks")

            // The scan's own columns are untouched by an analysis.
            let row = try await bench.row(bounce.id!)
            #expect(row.size == bounce.size)
            #expect(row.mtime == bounce.mtime)
            #expect(row.path == bounce.path)
        }
    }

    @Test func nilLoudnessFieldsRoundTripAsNil() async throws {
        try await Self.withBench { bench in
            let bounce = try await bench.bounce(named: "mix v3.wav")
            let silent = StoredBounceAnalysis(
                hash: String(repeating: "0", count: 64),
                duration: 0.5,
                sampleRate: 48_000,
                peaksPath: "/silent.peaks")
            try await bench.store.saveBounceAnalysis(silent, bounceID: bounce.id!)
            #expect(try await bench.store.bounceAnalysis(bounceID: bounce.id!) == silent)
        }
    }

    @Test func anAnalysisBuiltFromALoudnessResultDropsTheInfinities() {
        let silence = LoudnessResult(
            integratedLUFS: -.infinity,
            shortTermMaxLUFS: -.infinity,
            momentaryMaxLUFS: -.infinity,
            loudnessRange: 0,
            truePeakDBTP: -.infinity,
            samplePeakDBFS: -.infinity,
            correlation: 0,
            frameCount: 4410,
            durationSeconds: 0.1)
        let analysis = StoredBounceAnalysis(
            hash: "deadbeef", peaksPath: "/a.peaks", sampleRate: 44_100, loudness: silence)
        #expect(analysis.lufsI == nil)
        #expect(analysis.truePeak == nil)
        #expect(analysis.lra == 0)
        #expect(analysis.correlation == 0)
        #expect(analysis.duration == 0.1)
        #expect(analysis.sampleRate == 44_100)
    }

    @Test func readingAnUnanalysedOrUnknownBounceGivesNil() async throws {
        try await Self.withBench { bench in
            let bounce = try await bench.bounce(named: "mix v3.wav")
            #expect(try await bench.store.bounceAnalysis(bounceID: bounce.id!) == nil)
            #expect(try await bench.store.bounceAnalysis(bounceID: 9_999) == nil)
            #expect(try await bench.store.peaks(forBounceID: bounce.id!) == nil)
        }
    }

    @Test func savingAgainstAMissingBounceIsAnError() async throws {
        try await Self.withBench { bench in
            await #expect(throws: ShelfStoreError.unknownBounce(id: 4_242)) {
                try await bench.store.saveBounceAnalysis(
                    Self.analysis(hash: "abc123abc123abc1", peaksPath: "/p.peaks"),
                    bounceID: 4_242)
            }
        }
    }

    // MARK: - Peaks files

    @Test func peaksAreWrittenBesideTheDatabaseAndReadBackThroughTheBounce() async throws {
        try await Self.withBench { bench in
            let bounce = try await bench.bounce(named: "mix v3.wav")
            let written = try await Self.analyse(bench, "mix v3.wav")

            #expect(
                bench.store.peaksDirectory.path
                    == bench.database.fileURL.deletingLastPathComponent()
                        .appendingPathComponent("peaks").path)
            #expect(written.peaksPath.hasPrefix(bench.store.peaksDirectory.path + "/"))
            #expect(written.peaksPath.hasSuffix("\(written.hash).peaks"))
            // Principle 2: nothing Shelf creates lands in the project folder.
            #expect(!written.peaksPath.hasPrefix(bench.folder.path))
            #expect(FileManager.default.fileExists(atPath: written.peaksPath))

            let read = try #require(try await bench.store.peaks(forBounceID: bounce.id!))
            #expect(read == Self.peaks())
        }
    }

    @Test func twoBouncesWithIdenticalAudioShareOnePeaksFile() async throws {
        let same = Data("identical export".utf8)
        try await Self.withBench(files: ["a.wav": same, "b.wav": same]) { bench in
            let first = try await Self.analyse(bench, "a.wav")
            let second = try await Self.analyse(bench, "b.wav")
            #expect(first.hash == second.hash)
            #expect(first.peaksPath == second.peaksPath)
            let names = try FileManager.default.contentsOfDirectory(
                atPath: bench.store.peaksDirectory.path)
            #expect(names.filter { $0.hasSuffix(".peaks") }.count == 1)
        }
    }

    @Test func aPeaksNameThatIsNotAHashIsRefused() async throws {
        try await Self.withBench { bench in
            for bad in ["../../etc/passwd", "", "zzzz", "not a hash at all!", "/absolute/path"] {
                #expect(throws: ShelfStoreError.invalidPeaksHash(bad)) {
                    try bench.store.peaksFileURL(hash: bad)
                }
            }
            let good = try bench.store.peaksFileURL(hash: String(repeating: "AB", count: 32))
            #expect(good.lastPathComponent == String(repeating: "ab", count: 32) + ".peaks")
        }
    }

    @Test func pruningRemovesOrphanedPeaksAndKeepsReferencedOnes() async throws {
        try await Self.withBench { bench in
            let kept = try await Self.analyse(bench, "mix v3.wav")
            let orphan = try bench.store.writePeaks(
                Self.peaks(), hash: String(repeating: "f", count: 64))
            #expect(FileManager.default.fileExists(atPath: orphan))

            // A file written seconds ago is left alone: a prune must not race an analysis that has
            // written its peaks but not yet saved the row.
            #expect(try await bench.store.prunePeaks().isEmpty)
            #expect(FileManager.default.fileExists(atPath: orphan))

            let removed = try await bench.store.prunePeaks(olderThan: -60)
            #expect(removed == [orphan])
            #expect(!FileManager.default.fileExists(atPath: orphan))
            #expect(FileManager.default.fileExists(atPath: kept.peaksPath))
        }
    }

    @Test func pruningAProjectsPeaksFollowsTheBounceRowsAway() async throws {
        try await Self.withBench { bench in
            let analysis = try await Self.analyse(bench, "mix v3.wav")
            try await bench.store.deleteProject(id: bench.projectID)
            let removed = try await bench.store.prunePeaks(olderThan: -60)
            #expect(removed == [analysis.peaksPath])
            #expect(!FileManager.default.fileExists(atPath: analysis.peaksPath))
        }
    }

    // MARK: - Finding the work

    @Test func aBounceWithNoAnalysisNeedsOne() async throws {
        try await Self.withBench { bench in
            let needing = try await bench.store.bouncesNeedingAnalysis()
            #expect(needing.map(\.path) == [bench.fileURL("mix v3.wav").path])
        }
    }

    @Test func anUnchangedBounceDoesNotNeedAnalysing() async throws {
        try await Self.withBench { bench in
            try await Self.analyse(bench, "mix v3.wav")
            #expect(try await bench.store.bouncesNeedingAnalysis().isEmpty)
            // And still not on the next launch.
            #expect(try await bench.store.bouncesNeedingAnalysis().isEmpty)
        }
    }

    @Test func aReExportedBounceNeedsAnalysingAgain() async throws {
        try await Self.withBench { bench in
            try await Self.analyse(bench, "mix v3.wav")
            let url = bench.fileURL("mix v3.wav")
            try Data("a louder master, longer than the first".utf8).write(to: url)

            let needing = try await bench.store.bouncesNeedingAnalysis()
            #expect(needing.map(\.path) == [url.path])
            // The stale numbers are still on the row until the new analysis lands; the queue is
            // what stops them being trusted.
            #expect(try await bench.store.bounceAnalysis(bounceID: needing[0].id!) != nil)

            try await Self.analyse(bench, "mix v3.wav")
            #expect(try await bench.store.bouncesNeedingAnalysis().isEmpty)
        }
    }

    @Test func aBounceWhosePeaksFileWentMissingNeedsAnalysingAgain() async throws {
        try await Self.withBench { bench in
            let analysis = try await Self.analyse(bench, "mix v3.wav")
            try FileManager.default.removeItem(atPath: analysis.peaksPath)
            #expect(
                try await bench.store.bouncesNeedingAnalysis().map(\.path)
                    == [bench.fileURL("mix v3.wav").path])
        }
    }

    @Test func aTouchedFileIsReStampedRatherThanReAnalysed() async throws {
        try await Self.withBench { bench in
            try await Self.analyse(bench, "mix v3.wav")
            let url = bench.fileURL("mix v3.wav")
            let bounce = try await bench.bounce(named: "mix v3.wav")
            let touched = Date().addingTimeInterval(5_000)
            try FileManager.default.setAttributes([.modificationDate: touched], ofItemAtPath: url.path)

            #expect(try await bench.store.bouncesNeedingAnalysis().isEmpty)

            let row = try await bench.row(bounce.id!)
            #expect(abs(row.mtime - touched.timeIntervalSince1970) < 0.001)
            #expect(row.lufsI == -8.42)
        }
    }

    @Test func theQueueSkipsABounceWhoseFileHasGone() async throws {
        try await Self.withBench(files: ["gone.wav": Data("x".utf8), "here.wav": Data("y".utf8)]) {
            bench in
            try FileManager.default.removeItem(at: bench.fileURL("gone.wav"))
            let needing = try await bench.store.bouncesNeedingAnalysis()
            #expect(needing.map(\.path) == [bench.fileURL("here.wav").path])
        }
    }

    @Test func theQueueCoversEveryProject() async throws {
        try await Self.withBench { bench in
            let other = bench.database.fileURL
                .deletingLastPathComponent()
                .appendingPathComponent("Projects/Triple Point", isDirectory: true)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            let url = other.appendingPathComponent("rough.wav")
            try Data("another project".utf8).write(to: url)
            let stamp = try Fixture.attributes(ofFileAt: url.path)
            try await bench.store.save(
                ProjectScanInput(
                    folderPath: other.path,
                    displayName: "Triple Point",
                    bounces: [
                        BounceRecord(path: url.path, size: stamp.size, mtime: stamp.mtime)
                    ]))

            let needing = try await bench.store.bouncesNeedingAnalysis()
            #expect(needing.count == 2)
            #expect(Set(needing.map(\.path)) == [bench.fileURL("mix v3.wav").path, url.path])
            for bounce in needing { #expect(bounce.id != nil) }
        }
    }
}
