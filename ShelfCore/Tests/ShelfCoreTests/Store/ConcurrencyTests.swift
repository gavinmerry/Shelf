import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("Concurrency")
struct ConcurrencyTests {
    @Test func aReadDuringALongWriteSeesTheLastCommittedSnapshot() async throws {
        try await withTempDatabase { database in
            _ = try await makeProject(database, folderPath: "/tmp/before", displayName: "Before")

            let (writeStarted, startedContinuation) = AsyncStream<Void>.makeStream()
            let readFinished = DispatchSemaphore(value: 0)

            async let writing: Void = database.write { db in
                try db.execute(
                    sql: "INSERT INTO project (folder_path, display_name, status, notes, archived) VALUES (?, ?, 'idea', '', 0)",
                    arguments: ["/tmp/during", "During"])
                let statement = try db.makeStatement(
                    sql: "INSERT INTO library_folder (path, added_at) VALUES (?, ?)")
                for index in 0..<2_000 {
                    try statement.execute(arguments: ["/tmp/folder/\(index)", Date()])
                }
                startedContinuation.yield()
                startedContinuation.finish()
                // Hold the transaction open on GRDB's writer queue while the reader runs.
                readFinished.wait()
            }

            var iterator = writeStarted.makeAsyncIterator()
            await iterator.next()

            let duringWrite = try await database.library.projects()
            #expect(duringWrite.map(\.displayName) == ["Before"])
            #expect(try await database.library.libraryFolders().isEmpty)

            readFinished.signal()
            try await writing

            #expect(try await database.library.projects().count == 2)
            #expect(try await database.library.libraryFolders().count == 2_000)
        }
    }

    @Test func concurrentWritesSerialiseIntoUniqueTodoPositions() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<8 {
                    group.addTask {
                        _ = try await database.userData.addTodo("task \(index)", projectID: projectID)
                    }
                }
                try await group.waitForAll()
            }

            let todos = try await database.userData.todos(projectID: projectID)
            #expect(todos.count == 8)
            #expect(todos.map(\.position) == Array(0..<8))
            #expect(Set(todos.map(\.text)).count == 8)
        }
    }

    @Test func manyReadersRunWhileAScanIsBeingWritten() async throws {
        try await withTempDatabase { database in
            let projects = (0..<40).map { index in
                ProjectScanInput(
                    folderPath: "/tmp/Projects/P\(index)",
                    displayName: "P\(index)",
                    sets: [SetScanInput(
                        setFile: SetFileRecord(path: "/tmp/Projects/P\(index)/set.als", tempo: 139.5),
                        samples: (0..<12).map { _ in SampleRefRecord(status: .missing) })],
                    currentSetPath: "/tmp/Projects/P\(index)/set.als")
            }

            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    _ = try await database.library.save(projects, batchSize: 5)
                }
                for _ in 0..<20 {
                    group.addTask {
                        // Reads must never fail or block forever while the scan is writing.
                        _ = try await database.library.projectSummaries()
                        _ = try await database.library.statusCounts()
                    }
                }
                try await group.waitForAll()
            }

            let summaries = try await database.library.projectSummaries()
            #expect(summaries.count == 40)
            #expect(summaries.allSatisfy { $0.missingSampleCount == 12 })
        }
    }

    @MainActor
    @Test func theMainActorCanReadWhileABackgroundTaskWrites() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let writer = Task.detached {
                try await database.userData.setNotes("written off the main actor", projectID: projectID)
                try await database.userData.setStatus(.mixing, projectID: projectID)
            }
            _ = try await database.library.projectSummaries()
            try await writer.value

            let data = try #require(try await database.userData.userData(projectID: projectID))
            #expect(data.notes == "written off the main actor")
            #expect(data.status == .mixing)
        }
    }
}
