import Foundation
import Testing
@testable import ShelfCore

@Suite("Notes and tags CSV export")
struct CSVExportTests {
    @Test func quotesFieldsThatNeedIt() {
        #expect(CSV.field("plain") == "plain")
        #expect(CSV.field("has, comma") == "\"has, comma\"")
        #expect(CSV.field("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(CSV.field("two\nlines") == "\"two\nlines\"")
        #expect(CSV.field("carriage\rreturn") == "\"carriage\rreturn\"")
        #expect(CSV.field("") == "")
    }

    @Test func exportsHeaderAndOneRowPerProject() async throws {
        try await withTempDatabase { database in
            let a = try await makeProject(database, folderPath: "/tmp/a", displayName: "Alpha")
            let b = try await makeProject(database, folderPath: "/tmp/b", displayName: "Beta")
            try await database.userData.setStatus(.mixing, projectID: a)
            try await database.userData.setRating(4, projectID: a)
            try await database.userData.setNotes("needs a new intro", projectID: a)
            try await database.userData.setTags(["ukg", "dub"], projectID: a)
            try await database.userData.addTodo("fix the hats", projectID: a)
            try await database.userData.setStatus(.idea, projectID: b)

            let csv = try await database.userData.notesAndTagsCSV()
            let lines = csv.split(separator: "\n", omittingEmptySubsequences: false)
            #expect(lines.first == "Project,Path,Status,Rating,Tags,Notes,To-dos")
            #expect(csv.hasSuffix("\n"))
            #expect(lines.contains("Alpha,/tmp/a,Mixing,4,\"dub, ukg\",needs a new intro,[ ] fix the hats"))
            #expect(lines.contains("Beta,/tmp/b,Idea,,,,"))
        }
    }

    @Test func notesContainingCommasQuotesAndNewlinesSurvive() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database, folderPath: "/tmp/Odd, Name", displayName: "Odd, Name")
            try await database.userData.setNotes("Line one, with a comma\nLine \"two\"", projectID: projectID)
            try await database.userData.setTags(["needs, work", "a \"quoted\" tag"], projectID: projectID)

            let csv = try await database.userData.notesAndTagsCSV()
            #expect(csv.contains("\"Odd, Name\",\"/tmp/Odd, Name\""))
            #expect(csv.contains("\"Line one, with a comma\nLine \"\"two\"\"\""))
            #expect(csv.contains("\"a \"\"quoted\"\" tag, needs, work\""))

            // Re-parsing the export gives back the original values.
            let rows = parseCSV(csv)
            #expect(rows.count == 2)
            #expect(rows[1][0] == "Odd, Name")
            #expect(rows[1][1] == "/tmp/Odd, Name")
            #expect(rows[1][5] == "Line one, with a comma\nLine \"two\"")
            #expect(rows[1][4] == "a \"quoted\" tag, needs, work")
        }
    }

    @Test func doneTodosAreTicked() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database)
            let first = try await database.userData.addTodo("fix the hats", projectID: projectID)
            _ = try await database.userData.addTodo("ride the vocal", projectID: projectID)
            try await database.userData.setTodoDone(true, todoID: first.id!)

            let rows = parseCSV(try await database.userData.notesAndTagsCSV())
            #expect(rows[1][6] == "[x] fix the hats\n[ ] ride the vocal")
        }
    }

    @Test func writesToAFile() async throws {
        try await withTempDatabase { database in
            let projectID = try await makeProject(database, displayName: "Night Bus Home")
            try await database.userData.setNotes("hello", projectID: projectID)

            let url = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("shelf-export-\(UUID().uuidString).csv")
            defer { try? FileManager.default.removeItem(at: url) }
            try await database.userData.writeNotesAndTagsCSV(to: url)

            let written = try String(contentsOf: url, encoding: .utf8)
            #expect(written == (try await database.userData.notesAndTagsCSV()))
            #expect(written.contains("Night Bus Home"))
        }
    }

    @Test func exportOfAnEmptyLibraryIsJustTheHeader() async throws {
        try await withTempDatabase { database in
            let csv = try await database.userData.notesAndTagsCSV()
            #expect(csv == "Project,Path,Status,Rating,Tags,Notes,To-dos\n")
        }
    }
}

/// A deliberately small RFC 4180 reader, so the export is checked by parsing it rather than by
/// matching the string the writer produced.
private func parseCSV(_ text: String) -> [[String]] {
    var rows: [[String]] = []
    var fields: [String] = []
    var field = ""
    var inQuotes = false
    let characters = Array(text)
    var index = 0
    while index < characters.count {
        let character = characters[index]
        if inQuotes {
            if character == "\"" {
                if index + 1 < characters.count, characters[index + 1] == "\"" {
                    field.append("\"")
                    index += 1
                } else {
                    inQuotes = false
                }
            } else {
                field.append(character)
            }
        } else {
            switch character {
            case "\"": inQuotes = true
            case ",":
                fields.append(field)
                field = ""
            case "\n":
                fields.append(field)
                rows.append(fields)
                fields = []
                field = ""
            default: field.append(character)
            }
        }
        index += 1
    }
    if !field.isEmpty || !fields.isEmpty {
        fields.append(field)
        rows.append(fields)
    }
    return rows
}
