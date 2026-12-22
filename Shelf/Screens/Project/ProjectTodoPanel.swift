import ShelfCore
import SwiftUI

/// The to-do checklist and free-text notes (DESIGN.md §3.2).
///
/// This is the one thing on the page that cannot be recreated by rescanning, so every edit is
/// written straight through: to-dos to `database.userData`, notes to `AppModel.setNotes`. The
/// local copy is updated optimistically and reloaded if the write fails.
struct ProjectTodoPanel: View {
    @Environment(AppModel.self) private var model

    let projectID: Int64
    let notes: String

    @State private var todos: [TodoItem] = []
    @State private var draft = ""
    @State private var notesText = ""
    @State private var editingID: Int64?
    @State private var editingText = ""
    @State private var loadedProjectID: Int64?

    private var store: UserDataStore { model.database.userData }

    var body: some View {
        ShelfPanel("To-do") {
            todoList
            addField
            notesSection
        }
        .task(id: projectID) { await reload() }
    }

    // MARK: - To-dos

    @ViewBuilder
    private var todoList: some View {
        if todos.isEmpty {
            Text("Nothing on the list yet.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        } else {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
                ForEach(Array(todos.enumerated()), id: \.element.id) { index, todo in
                    row(todo, at: index)
                }
            }
        }
    }

    private func row(_ todo: TodoItem, at index: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ShelfMetrics.Padding.inset) {
            Toggle("", isOn: Binding(
                get: { todo.done },
                set: { value in setDone(value, todo: todo, at: index) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .accessibilityLabel(todo.text)

            label(for: todo, at: index)
            Spacer(minLength: 0)
        }
        .contextMenu { menu(for: todo, at: index) }
    }

    @ViewBuilder
    private func label(for todo: TodoItem, at index: Int) -> some View {
        if editingID != nil, editingID == todo.id {
            TextField("To-do", text: $editingText)
                .textFieldStyle(.roundedBorder)
                .onSubmit { commitEdit(todo, at: index) }
        } else {
            Text(todo.text)
                .shelfFont(.body)
                .foregroundStyle(todo.done ? ShelfColor.muted : ShelfColor.text)
                .strikethrough(todo.done, color: ShelfColor.muted)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture(count: 2) { beginEdit(todo) }
        }
    }

    @ViewBuilder
    private func menu(for todo: TodoItem, at index: Int) -> some View {
        Button("Edit\(ShelfGlyph.ellipsis)") { beginEdit(todo) }
        Button("Move up") { move(from: index, to: index - 1) }
            .disabled(index == 0)
        Button("Move down") { move(from: index, to: index + 1) }
            .disabled(index == todos.count - 1)
        Divider()
        Button("Delete", role: .destructive) { delete(todo, at: index) }
    }

    private var addField: some View {
        TextField("Add a to-do", text: $draft)
            .textFieldStyle(.roundedBorder)
            .onSubmit(addTodo)
    }

    // MARK: - Notes

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
            ShelfSectionLabel("Notes")
            ShelfTextArea(
                text: $notesText,
                prompt: "What needs doing in this project?",
                minHeight: 84)
            .onChange(of: notesText) { _, value in
                guard loadedProjectID == projectID else { return }
                Task { await model.setNotes(value, projectID: projectID) }
            }
        }
    }

    // MARK: - Writes

    private func reload() async {
        loadedProjectID = nil
        notesText = notes
        todos = (try? await store.todos(projectID: projectID)) ?? []
        loadedProjectID = projectID
    }

    private func addTodo() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        Task {
            if let added = try? await store.addTodo(text, projectID: projectID) {
                todos.append(added)
            } else {
                await reload()
            }
        }
    }

    private func setDone(_ done: Bool, todo: TodoItem, at index: Int) {
        guard let id = todo.id, todos.indices.contains(index) else { return }
        todos[index].done = done
        Task {
            do {
                try await store.setTodoDone(done, todoID: id)
            } catch {
                await reload()
            }
        }
    }

    private func beginEdit(_ todo: TodoItem) {
        editingText = todo.text
        editingID = todo.id
    }

    private func commitEdit(_ todo: TodoItem, at index: Int) {
        let text = editingText.trimmingCharacters(in: .whitespacesAndNewlines)
        editingID = nil
        guard let id = todo.id, !text.isEmpty, text != todo.text else { return }
        if todos.indices.contains(index) { todos[index].text = text }
        Task {
            do {
                try await store.setTodoText(text, todoID: id)
            } catch {
                await reload()
            }
        }
    }

    private func delete(_ todo: TodoItem, at index: Int) {
        guard let id = todo.id, todos.indices.contains(index) else { return }
        todos.remove(at: index)
        Task {
            do {
                try await store.deleteTodo(id: id)
            } catch {
                await reload()
            }
        }
    }

    /// Reordering has to stick, so the new order is written as positions 0…n−1 immediately.
    private func move(from index: Int, to destination: Int) {
        guard todos.indices.contains(index), todos.indices.contains(destination) else { return }
        var reordered = todos
        let moved = reordered.remove(at: index)
        reordered.insert(moved, at: destination)
        todos = reordered
        let ids = reordered.compactMap(\.id)
        Task {
            do {
                try await store.reorderTodos(projectID: projectID, orderedIDs: ids)
            } catch {
                await reload()
            }
        }
    }
}
