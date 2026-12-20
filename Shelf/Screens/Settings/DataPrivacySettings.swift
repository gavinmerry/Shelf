import AppKit
import ShelfCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Data & privacy (DESIGN.md §3.5).
struct DataPrivacySettings: View {
    @Environment(AppModel.self) private var model

    @State private var isConfirmingRebuild = false
    @State private var isExporting = false
    @State private var message: String?
    @State private var failure: String?

    var body: some View {
        Section {
            summary
            databaseRow
            buttons
        } header: {
            ShelfSectionHeader("Data & privacy")
        }
        .alert("Rebuild the library?", isPresented: $isConfirmingRebuild) {
            Button("Rebuild", role: .destructive) { rebuild() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Shelf forgets every set, bounce and installed plugin it has read, then scans "
                + "your folders again. Your notes, tags, ratings and to-dos are kept, and nothing "
                + "in your project folders changes.")
        }
    }

    private var summary: some View {
        Text("Everything stays on this Mac. Notes, tags and ratings are kept in one small "
            + "library file.")
            .shelfFont(.body)
            .foregroundStyle(ShelfColor.text2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var databaseRow: some View {
        LabeledContent {
            Button("Show in Finder") { FolderPicker.revealInFinder(model.database.path) }
                .buttonStyle(.shelfQuiet)
        } label: {
            ShelfPathLabel(SettingsPath.abbreviated(model.database.path))
        }
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                Button("Export notes & tags (CSV)") { export() }
                    .buttonStyle(.shelfSecondary)
                    .disabled(isExporting)

                Button("Rebuild library") { isConfirmingRebuild = true }
                    .buttonStyle(.shelfSecondary)
                    .disabled(model.scan.isRunning)

                Spacer(minLength: 0)

                if isExporting {
                    ProgressView().controlSize(.small)
                }
            }

            if let failure {
                SettingsCaption(failure)
            } else if let message {
                SettingsCaption(message)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Actions

    private func export() {
        let panel = NSSavePanel()
        panel.title = "Export notes & tags"
        panel.message = "Shelf writes one row per project: name, path, status, rating, tags, "
            + "notes and to-dos."
        panel.prompt = "Export"
        panel.nameFieldStringValue = "Shelf notes and tags.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        isExporting = true
        let store = model.database.userData
        Task { @MainActor in
            do {
                try await store.writeNotesAndTagsCSV(to: url)
                failure = nil
                message = "Exported to \(SettingsPath.abbreviated(url.path))."
            } catch {
                message = nil
                failure = "Shelf could not write that file: \(error.localizedDescription)"
            }
            isExporting = false
        }
    }

    private func rebuild() {
        let library = model.database.library
        Task { @MainActor in
            do {
                try await library.clearScanData()
                failure = nil
                message = nil
                await model.reload()
                model.rescan()
            } catch {
                failure = "Shelf could not clear the library: \(error.localizedDescription)"
            }
        }
    }
}
