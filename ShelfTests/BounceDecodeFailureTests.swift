import Foundation
import ShelfCore
import Testing
@testable import Shelf

/// A real decode failure through the real decoder.
///
/// The fake analyser in `ShelfCore`'s tests proves the indexer's bookkeeping; this proves that
/// what AVFoundation actually throws for a file that is not audio lands as one recorded failure
/// and not a thrown run. A library of 54 bounces contains something odd.
@Suite("A bounce that cannot be decoded", .serialized)
struct BounceDecodeFailureTests {
    @Test("One corrupt bounce is reported and the rest are still measured",
          .timeLimit(.minutes(2)))
    func aCorruptBounceDoesNotStopTheRun() async throws {
        let root = try RefreshTestSupport.makeTempRoot("decode-failure")
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        let project = try RefreshTestSupport.makeProject(
            in: library, named: "Night Bus Home", bounce: "good.wav")
        try Data("RIFF but not really".utf8).write(
            to: project.appendingPathComponent("broken.wav", isDirectory: false))

        let database = try ShelfDatabase(
            fileURL: root.appendingPathComponent("app/library.db", isDirectory: false))
        var options = LibraryIndexOptions()
        options.parsesBackups = false
        let indexer = LiveLibraryIndexer(database: database, bounceAnalyser: LiveBounceAnalyser())

        let summary = try await indexer.refresh(roots: [library], options: options) { _ in }

        #expect(summary.bouncesAnalysed == 1)
        #expect(summary.bouncesFailed == 1)
        let failure = try #require(
            summary.failures.first { $0.path?.hasSuffix("broken.wav") == true })
        #expect(failure.message.contains("broken.wav"))

        let projectID = try #require(await database.library.projects().first?.id)
        let bounces = try await database.library.bounces(projectID: projectID)
        #expect(bounces.count == 2)
        let good = try #require(bounces.first { $0.path.hasSuffix("good.wav") })
        #expect(good.hash != nil)
        #expect(good.peaksPath != nil)
        let broken = try #require(bounces.first { $0.path.hasSuffix("broken.wav") })
        #expect(broken.hash == nil)
        #expect(broken.peaksPath == nil)
    }
}
