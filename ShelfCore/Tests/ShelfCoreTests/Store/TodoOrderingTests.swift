import Foundation
import Testing
@testable import ShelfCore

@Suite("To-do ordering")
struct TodoOrderingTests {
    @Test func todosKeepTheOrderTheyWereAddedIn() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            for text in ["fix the hats", "ride the vocal", "bounce a rough"] {
                _ = try await database.userData.addTodo(text, projectID: projectID)
            }
            let todos = try await database.userData.todos(projectID: projectID)
            #expect(todos.map(\.text) == ["fix the hats", "ride the vocal", "bounce a rough"])
            #expect(todos.map(\.position) == [0, 1, 2])
        }
    }

    @Test func reorderingPersistsAcrossReopeningTheDatabase() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            var ids: [Int64] = []
            for text in ["a", "b", "c", "d"] {
                ids.append(try await database.userData.addTodo(text, projectID: projectID).id!)
            }

            let reversed = ids.reversed().map { $0 }
            try await database.userData.reorderTodos(projectID: projectID, orderedIDs: reversed)

            let afterReorder = try await database.userData.todos(projectID: projectID)
            #expect(afterReorder.map(\.text) == ["d", "c", "b", "a"])
            #expect(afterReorder.map(\.position) == [0, 1, 2, 3])

            let reopened = try ShelfDatabase(fileURL: database.fileURL)
            let afterReopen = try await reopened.userData.todos(projectID: projectID)
            #expect(afterReopen.map(\.text) == ["d", "c", "b", "a"])
        }
    }

    @Test func reorderingWithAPartialListKeepsTheRestInOrder() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            var ids: [Int64] = []
            for text in ["a", "b", "c", "d"] {
                ids.append(try await database.userData.addTodo(text, projectID: projectID).id!)
            }

            // Only "c" is named; a, b and d keep their relative order behind it.
            try await database.userData.reorderTodos(projectID: projectID, orderedIDs: [ids[2]])
            #expect(try await database.userData.todos(projectID: projectID).map(\.text)
                == ["c", "a", "b", "d"])
        }
    }

    @Test func reorderingIgnoresIdsFromAnotherProject() async throws {
        try await withTempDatabase { database in
            let a = try await makeProject(database, folderPath: "/tmp/a", displayName: "A")
            let b = try await makeProject(database, folderPath: "/tmp/b", displayName: "B")
            let first = try await database.userData.addTodo("mine", projectID: a).id!
            let other = try await database.userData.addTodo("theirs", projectID: b).id!

            try await database.userData.reorderTodos(projectID: a, orderedIDs: [other, first])

            #expect(try await database.userData.todos(projectID: a).map(\.text) == ["mine"])
            #expect(try await database.userData.todos(projectID: b).map(\.text) == ["theirs"])
            #expect(try await database.userData.todos(projectID: b).map(\.position) == [0])
        }
    }

    @Test func movingWithSwiftUIOffsets() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            for text in ["a", "b", "c", "d"] {
                _ = try await database.userData.addTodo(text, projectID: projectID)
            }

            try await database.userData.moveTodos(projectID: projectID, fromOffsets: [3], toOffset: 0)
            #expect(try await database.userData.todos(projectID: projectID).map(\.text)
                == ["d", "a", "b", "c"])

            try await database.userData.moveTodos(projectID: projectID, fromOffsets: [0], toOffset: 4)
            #expect(try await database.userData.todos(projectID: projectID).map(\.text)
                == ["a", "b", "c", "d"])

            try await database.userData.moveTodos(projectID: projectID, fromOffsets: [0, 1], toOffset: 4)
            #expect(try await database.userData.todos(projectID: projectID).map(\.text)
                == ["c", "d", "a", "b"])
        }
    }

    /// A multi-selection drag can land on an element that is itself being moved.
    @Test func movingASplitSelectionOntoOneOfItsOwnMembers() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            for text in ["a", "b", "c", "d"] {
                _ = try await database.userData.addTodo(text, projectID: projectID)
            }

            try await database.userData.moveTodos(projectID: projectID, fromOffsets: [0, 2], toOffset: 2)

            #expect(try await database.userData.todos(projectID: projectID).map(\.text)
                == ["b", "a", "c", "d"])
            #expect(try await database.userData.todos(projectID: projectID).map(\.position)
                == [0, 1, 2, 3])
        }
    }

    @Test func movingMatchesTheStandardMoveSemantics() {
        let ids: [Int64] = [1, 2, 3, 4]
        #expect(UserDataStore.reordered(ids, fromOffsets: [1], toOffset: 1) == [1, 2, 3, 4])
        #expect(UserDataStore.reordered(ids, fromOffsets: [0], toOffset: 1) == [1, 2, 3, 4])
        #expect(UserDataStore.reordered(ids, fromOffsets: [0], toOffset: 4) == [2, 3, 4, 1])
        #expect(UserDataStore.reordered(ids, fromOffsets: [3], toOffset: 0) == [4, 1, 2, 3])
        #expect(UserDataStore.reordered(ids, fromOffsets: [0, 2], toOffset: 2) == [2, 1, 3, 4])
        #expect(UserDataStore.reordered(ids, fromOffsets: [1, 3], toOffset: 0) == [2, 4, 1, 3])
        #expect(UserDataStore.reordered(ids, fromOffsets: [9], toOffset: 0) == [1, 2, 3, 4])
    }

    @Test func reorderingToleratesRepeatedIds() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            var ids: [Int64] = []
            for text in ["a", "b", "c"] {
                ids.append(try await database.userData.addTodo(text, projectID: projectID).id!)
            }

            try await database.userData.reorderTodos(
                projectID: projectID,
                orderedIDs: [ids[2], ids[2], ids[0]])

            let todos = try await database.userData.todos(projectID: projectID)
            #expect(todos.map(\.text) == ["c", "a", "b"])
            #expect(todos.map(\.position) == [0, 1, 2])
        }
    }

    @Test func deletingClosesTheGapInPositions() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            var ids: [Int64] = []
            for text in ["a", "b", "c"] {
                ids.append(try await database.userData.addTodo(text, projectID: projectID).id!)
            }

            try await database.userData.deleteTodo(id: ids[1])

            let todos = try await database.userData.todos(projectID: projectID)
            #expect(todos.map(\.text) == ["a", "c"])
            #expect(todos.map(\.position) == [0, 1])

            let added = try await database.userData.addTodo("d", projectID: projectID)
            #expect(added.position == 2)
        }
    }

    @Test func doneFlagsAndTextEdits() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let todo = try await database.userData.addTodo("fix the hats", projectID: projectID)
            try await database.userData.setTodoDone(true, todoID: todo.id!)
            try await database.userData.setTodoText("fix the hats (again)", todoID: todo.id!)

            let stored = try #require(try await database.userData.todos(projectID: projectID).first)
            #expect(stored.done)
            #expect(stored.text == "fix the hats (again)")
            #expect(stored.position == 0)
        }
    }
}
