import Foundation
import GRDB
import Testing
@testable import ShelfCore

@Suite("User data")
struct UserDataTests {
    @Test func statusRatingAndNotesRoundTrip() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let fresh = try #require(try await database.userData.userData(projectID: projectID))
            #expect(fresh.status == .idea)
            #expect(fresh.rating == nil)
            #expect(fresh.notes.isEmpty)
            #expect(fresh.tags.isEmpty)
            #expect(fresh.todos.isEmpty)

            try await database.userData.setStatus(.finished, projectID: projectID)
            try await database.userData.setRating(5, projectID: projectID)
            try await database.userData.setNotes("Mastered 2 Nov.\nSecond line.", projectID: projectID)

            let data = try #require(try await database.userData.userData(projectID: projectID))
            #expect(data.status == .finished)
            #expect(data.rating == 5)
            #expect(data.notes == "Mastered 2 Nov.\nSecond line.")
        }
    }

    @Test func everyStatusIsStorable() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            for status in ProjectStatus.allCases {
                try await database.userData.setStatus(status, projectID: projectID)
                #expect(try await database.library.project(id: projectID)?.status == status)
            }
            #expect(ProjectStatus.allCases.map(\.displayName)
                == ["Idea", "In progress", "Mixing", "Finished", "Archived"])
        }
    }

    @Test func writingToAMissingProjectIsReported() async throws {
        try await withTempDatabase { database in
            await #expect(throws: ShelfStoreError.unknownProject(id: 404)) {
                try await database.userData.setStatus(.mixing, projectID: 404)
            }
            await #expect(throws: ShelfStoreError.unknownTodo(id: 404)) {
                try await database.userData.setTodoDone(true, todoID: 404)
            }
        }
    }

    @Test func tagsAreTrimmedDeduplicatedAndSorted() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            try await database.userData.addTag("  ukg  ", projectID: projectID)
            try await database.userData.addTag("ukg", projectID: projectID)
            try await database.userData.addTag("", projectID: projectID)
            try await database.userData.addTag("2-step", projectID: projectID)

            #expect(try await database.userData.tags(projectID: projectID) == ["2-step", "ukg"])

            try await database.userData.removeTag("ukg", projectID: projectID)
            #expect(try await database.userData.tags(projectID: projectID) == ["2-step"])

            try await database.userData.setTags(["garage", " garage ", "dub"], projectID: projectID)
            #expect(try await database.userData.tags(projectID: projectID) == ["dub", "garage"])
        }
    }

    @Test func tagCountsAndLookupFeedTheSidebar() async throws {
        try await withTempDatabase { database in
            let a = try await makeProject(database, folderPath: "/tmp/a", displayName: "A")
            let b = try await makeProject(database, folderPath: "/tmp/b", displayName: "B")
            try await database.userData.setTags(["ukg", "dub"], projectID: a)
            try await database.userData.setTags(["ukg"], projectID: b)

            let tags = try await database.userData.allTags()
            #expect(tags == [TagCount(tag: "dub", projectCount: 1), TagCount(tag: "ukg", projectCount: 2)])
            #expect(try await database.userData.projectIDs(withTag: "ukg") == [a, b].sorted())

            try await database.userData.renameTag("ukg", to: "UK garage")
            #expect(try await database.userData.allTags().map(\.tag) == ["dub", "UK garage"])
            #expect(try await database.userData.projectIDs(withTag: "UK garage").count == 2)

            try await database.userData.deleteTag("dub")
            #expect(try await database.userData.allTags().map(\.tag) == ["UK garage"])
        }
    }

    @Test func renamingATagMergesIntoAnExistingOne() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            try await database.userData.setTags(["ukg", "garage"], projectID: projectID)
            try await database.userData.renameTag("ukg", to: "garage")
            #expect(try await database.userData.tags(projectID: projectID) == ["garage"])
        }
    }
}
