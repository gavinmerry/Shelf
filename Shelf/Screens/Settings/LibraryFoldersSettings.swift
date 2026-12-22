import ShelfCore
import SwiftUI

/// Settings → Library folders (DESIGN.md §3.5).
struct LibraryFoldersSettings: View {
    @Environment(AppModel.self) private var model

    let settings: SettingsModel

    @State private var counts: [Int64: Int] = [:]
    @State private var onlineOnly: OnlineOnlyScan.Result?
    @State private var isChecking = false
    @State private var folderPendingRemoval: LibraryFolderRecord?
    @State private var isConfirmingRemoval = false

    private static let tip = "Tip: if a cloud storage app keeps some of these files online-only, "
        + "Live may have to download them when a set opens. Shelf will warn you if it spots "
        + "online-only files."

    /// The modifiers hang off the first `Section`, not the surrounding `Group`: a `Group` passes
    /// a modifier to every child, which would run the folder walk twice and declare two alerts.
    var body: some View {
        Group {
            Section {
                folderRows
                tipBanner
                actionButtons
            } header: {
                ShelfSectionHeader(
                    "Library folders",
                    subtitle: "Shelf looks for Live sets in these folders. It only reads them; "
                        + "nothing moves unless you ask.")
            }
            .task(id: model.libraryFolders) { await refresh() }
            .alert(
                "Stop scanning this folder?",
                isPresented: $isConfirmingRemoval,
                presenting: folderPendingRemoval
            ) { folder in
                Button("Remove", role: .destructive) { remove(folder) }
                Button("Cancel", role: .cancel) {}
            } message: { folder in
                Text("Shelf stops looking in \(SettingsPath.abbreviated(folder.path)). Projects it "
                    + "has already read stay in your library until the next scan. Nothing on disk "
                    + "changes.")
            }

            Section {
                watchRow
                backupFolderRow
                packLibraryRow
            }
        }
    }

    // MARK: - Folders

    @ViewBuilder
    private var folderRows: some View {
        if model.libraryFolders.isEmpty {
            SettingsCaption("No library folders yet. Add the folder that holds your Live projects.")
        } else {
            ForEach(model.libraryFolders) { folder in
                LabeledContent {
                    Button("Remove") {
                        folderPendingRemoval = folder
                        isConfirmingRemoval = true
                    }
                    .buttonStyle(.shelfQuiet)
                } label: {
                    VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
                        Text(SettingsPath.abbreviated(folder.path))
                            .shelfNumeric(.body)
                            .foregroundStyle(ShelfColor.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(folder.path)
                        folderMeta(folder)
                    }
                }
            }
        }
    }

    private func folderMeta(_ folder: LibraryFolderRecord) -> some View {
        let state = FolderState(folder: folder, count: counts[folder.id ?? -1], onlineOnly: onlineOnly)
        return HStack(spacing: 0) {
            Text(state.countText).shelfNumeric(.small)
            Text(state.suffix).shelfFont(.small)
        }
        .foregroundStyle(ShelfColor.muted)
        .lineLimit(1)
    }

    // MARK: - Tip

    @ViewBuilder
    private var tipBanner: some View {
        if let found = onlineOnly?.total, found > 0 {
            ShelfBanner(
                .warning,
                title: "\(ShelfFormat.count(found)) files in your library folders are online-only",
                message: Self.tip)
        } else {
            ShelfBanner(.warning, message: Self.tip, showsIcon: false)
        }
    }

    // MARK: - Buttons

    private var actionButtons: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.m) {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                Button("Add folder\(ShelfGlyph.ellipsis)") { addFolder() }
                    .buttonStyle(.shelfPrimary)

                Button("Scan whole Mac for sets") {}
                    .buttonStyle(.shelfSecondary)
                    .disabled(true)
                    .help("Not built yet. Add the folders that hold your Live sets instead.")

                Spacer(minLength: 0)

                if isChecking {
                    ProgressView().controlSize(.small)
                }
            }
            SettingsNotYetNote(
                text: "Scanning the whole Mac is not implemented, so the button stays off rather "
                    + "than pretending to work.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Options

    private var watchRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Toggle(
                "Watch folders and update the library as I save",
                isOn: settings.binding(\.watchFolders, SettingsKeys.watchLibraryFolders))
            SettingsCaption(watchCaption)
        }
    }

    private var watchCaption: String {
        if settings.values.watchFolders {
            return model.isWatchingFolders
                ? "Watching \(ShelfFormat.count(model.libraryFolders.count)) \(model.libraryFolders.count == 1 ? "folder" : "folders") now."
                : "Not watching yet. Shelf starts after the next scan, or at the next launch."
        }
        return model.isWatchingFolders
            ? "Shelf stops watching after the next scan, or at the next launch."
            : "Not watching. Rescan by hand to pick up new saves."
    }

    private var backupFolderRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Toggle(
                "Skip Live\(ShelfGlyph.apostrophe)s own Backup folders when listing versions",
                isOn: settings.binding(
                    \.skipLiveBackupFolders,
                    SettingsKeys.skipLiveBackupFolders,
                    onChange: rescanIfPossible))
            SettingsCaption(
                "Live writes an auto-backup of a set on every save. Changing this starts a new scan.")
        }
    }

    private var packLibraryRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Toggle(
                "Include Live Packs and Factory Packs as projects",
                isOn: settings.binding(
                    \.includePackLibraries,
                    AppSettingsKeys.includePackLibraries,
                    onChange: rescanIfPossible))
            SettingsCaption(packExplanation)
        }
    }

    /// The numbers are measured from the user's own Factory Packs folder (DESIGN.md §4.1).
    private var packExplanation: Text {
        Text("Off, because pack content is not your work. Factory Packs carries the same marker "
            + "folder a project does, so switching this on turns it into one giant project "
            + "wrapping ").shelfFont(.small)
            + Text(ShelfFormat.count(186)).shelfNumeric(.small)
            + Text(" nested projects and ").shelfFont(.small)
            + Text(ShelfFormat.count(160_334)).shelfNumeric(.small)
            + Text(" files listed as bounces. Shelf skips any folder named Factory Packs, and any "
                + "folder holding an Ableton Folder Info folder. Changing this starts a new scan.")
                .shelfFont(.small)
    }

    // MARK: - Actions

    private func addFolder() {
        guard let url = FolderPicker.chooseFolder(
            title: "Add a library folder",
            message: "Choose the folder that holds your Live projects. Shelf only reads it.",
            startingAt: AppModel.defaultLibraryURL)
        else { return }
        Task { await model.addLibraryFolder(url) }
    }

    private func remove(_ folder: LibraryFolderRecord) {
        guard let id = folder.id else { return }
        Task { await model.removeLibraryFolder(id: id) }
    }

    private func rescanIfPossible() {
        guard model.canScan else { return }
        model.rescan()
    }

    private func refresh() async {
        counts = (try? await model.database.library.projectCountsByLibraryFolder()) ?? [:]

        let paths = model.libraryFolders.map(\.path)
        guard !paths.isEmpty else {
            onlineOnly = nil
            return
        }
        isChecking = true
        onlineOnly = await Task.detached(priority: .utility) {
            OnlineOnlyScan.run(folders: paths)
        }.value
        isChecking = false
    }
}

/// Turns a folder row's facts into the one meta line the mockup shows beneath the path.
private struct FolderState {
    let countText: String
    let suffix: String

    init(folder: LibraryFolderRecord, count: Int?, onlineOnly: OnlineOnlyScan.Result?) {
        countText = ShelfFormat.count(count ?? 0)

        var parts = ["projects"]
        let url = URL(fileURLWithPath: folder.path, isDirectory: true)
        let values = try? url.resourceValues(forKeys: [.volumeIsInternalKey, .volumeIsRemovableKey])

        if !FileManager.default.fileExists(atPath: folder.path) {
            parts.append("not available right now")
        } else if values?.volumeIsRemovable == true || values?.volumeIsInternal == false {
            parts.append("external drive")
        }

        if let online = onlineOnly?.count(forFolder: folder.path) {
            if online > 0 {
                parts.append("some files kept online-only")
            } else if onlineOnly?.stoppedEarly == false {
                parts.append("files stored locally")
            }
        }

        suffix = " " + parts.joined(separator: ShelfGlyph.separator)
    }
}
