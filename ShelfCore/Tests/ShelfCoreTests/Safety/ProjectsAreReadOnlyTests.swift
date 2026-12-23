import Foundation
import ShelfTestSupport
import Testing
@testable import ShelfCore

/// DESIGN.md §1 principle 1, as an executable invariant: "Scanning, parsing, previewing and backing
/// up never modify a project folder or a set file", and principle 2: Shelf never writes its own data
/// into a project folder.
///
/// Each test takes a complete fingerprint of a real project tree, runs the real pipeline over it,
/// and demands the tree come back identical: same files, same bytes, same modification dates,
/// nothing added, nothing removed.
@Suite("Projects are read-only")
struct ProjectsAreReadOnlyTests {

    @Test("A full index leaves the project tree byte-for-byte identical")
    func indexingChangesNothing() async throws {
        try await withSafetyProjectTree { tree in
            let before = try tree.fingerprint()
            // The fingerprint is worthless if it did not actually see the awkward parts of the tree.
            #expect(before.entries[SafetyProjectTree.path(".MAKID/project-data.json")] != nil)
            #expect(before.entries[SafetyProjectTree.path("Icon")] != nil)
            #expect(before.entries[SafetyProjectTree.path("Backup/post_ben_ufo [2026-10-26 210033].als")] != nil)
            // Live's own analysis sidecars: 5 in Crop, 1 in Stems (fixtures/README.md). Shelf must
            // neither write nor refresh them.
            #expect(before.paths.filter { $0.hasSuffix(".asd") }.count == 6)
            #expect(before.entries.count > 20)

            let outcome = try await runPipeline(over: tree)

            // Proof the run did the work: a pipeline that found nothing could not have changed
            // anything either.
            #expect(outcome.indexedProjectNames == [SafetyProjectTree.projectFolderName])
            #expect(outcome.summary.setsParsed == 5)
            #expect(outcome.summary.failures.isEmpty)
            #expect(outcome.parsedTempos == [139.5])
            #expect(outcome.summary.missingSampleCount == 5)
            #expect(outcome.bounceFileNames == [SafetyProjectTree.bounceFileName])
            #expect(outcome.unusedSampleNames == [ShelfFixtures.unusedStemSampleName])

            let differences = try tree.fingerprint().differences(from: before)
            #expect(
                differences.isEmpty,
                "indexing modified the project tree:\n\(differences.joined(separator: "\n"))")
        }
    }

    @Test("Indexing the same project twice leaves the tree untouched both times")
    func indexingTwiceChangesNothing() async throws {
        try await withSafetyProjectTree { tree in
            let before = try tree.fingerprint()

            let first = try await runPipeline(over: tree)
            #expect(first.summary.setsParsed == 5)
            let afterFirst = try tree.fingerprint().differences(from: before)
            #expect(
                afterFirst.isEmpty,
                "the first run modified the project tree:\n\(afterFirst.joined(separator: "\n"))")

            let second = try await runPipeline(over: tree)
            // The second run takes the cached path through the indexer, which is the one that reads
            // each set's size and modification time rather than its bytes.
            #expect(second.summary.setsParsed == 0)
            #expect(second.summary.setsFromCache == 5)
            #expect(second.parsedTempos == [139.5])
            let afterSecond = try tree.fingerprint().differences(from: before)
            #expect(
                afterSecond.isEmpty,
                "the second run modified the project tree:\n\(afterSecond.joined(separator: "\n"))")
        }
    }

    @Test("A project folder that is read-only on disk still indexes, and is still left alone")
    func aReadOnlyProjectStillIndexes() async throws {
        try await withSafetyProjectTree { tree in
            try tree.setWritable(false)
            defer { try? tree.setWritable(true) }

            // The premise of this test: writing into the folder now really does fail. Without this
            // it would quietly pass on a machine where the lock had no effect.
            let probe = tree.projectFolder.appendingPathComponent("write-probe.txt")
            #expect(throws: (any Error).self) {
                try Data("x".utf8).write(to: probe)
            }
            try? FileManager().removeItem(at: probe)

            let before = try tree.fingerprint()
            let outcome = try await runPipeline(over: tree)

            #expect(outcome.indexedProjectNames == [SafetyProjectTree.projectFolderName])
            #expect(outcome.summary.setsParsed == 5)
            #expect(outcome.summary.failures.isEmpty)
            #expect(outcome.parsedTempos == [139.5])
            #expect(outcome.bounceFileNames == [SafetyProjectTree.bounceFileName])
            #expect(outcome.unusedSampleNames == [ShelfFixtures.unusedStemSampleName])

            let differences = try tree.fingerprint().differences(from: before)
            #expect(
                differences.isEmpty,
                "indexing a locked project modified it:\n\(differences.joined(separator: "\n"))")
        }
    }

    @Test("A truncated set is reported as a failure and the folder is still untouched")
    func aTruncatedSetIsReportedAndNothingIsRepaired() async throws {
        try await withSafetyProjectTree { tree in
            let truncatedName = "post_ben_ufo [2026-12-20 101500].als"
            try tree.addTruncatedBackup(named: truncatedName)

            let before = try tree.fingerprint()
            #expect(before.entries[SafetyProjectTree.path("Backup/\(truncatedName)")]?.size == 4)

            let outcome = try await runPipeline(over: tree)

            #expect(outcome.summary.setsParsed == 6)
            #expect(outcome.summary.failures.count == 1)
            let failure = try #require(outcome.summary.failures.first)
            #expect(failure.path.hasSuffix(truncatedName))
            #expect(!failure.reason.isEmpty)
            // The rest of the project still indexed around it.
            #expect(outcome.indexedProjectNames == [SafetyProjectTree.projectFolderName])
            #expect(outcome.parsedTempos == [139.5])

            let differences = try tree.fingerprint().differences(from: before)
            #expect(
                differences.isEmpty,
                "a failed parse modified the project tree:\n\(differences.joined(separator: "\n"))")
        }
    }
}
