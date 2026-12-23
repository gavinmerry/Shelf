import ShelfCore
import SwiftUI

/// The **Backup destinations** panel (DESIGN.md §3.3), with the three Add buttons.
struct DestinationsPanel: View {
    let destinations: [DestinationRecord]
    let status: (DestinationRecord) -> DestinationStatus?
    /// The one global schedule, shown on each card that is used for backups (GitHub #18).
    let schedule: BackupSchedulePolicy
    let onChanged: () -> Void

    @Environment(AppModel.self) private var model
    @State private var rejection: DestinationRejection?
    @State private var pendingRemoval: DestinationRecord?

    var body: some View {
        ShelfPanel("Backup destinations") {
            if destinations.isEmpty {
                Text("No destination yet. A destination is just a folder — an external drive, a "
                    + "network share, or a folder your cloud app syncs.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(destinations) { destination in
                    DestinationCard(
                        destination: destination,
                        status: status(destination),
                        schedule: schedule,
                        onRemove: { pendingRemoval = destination })
                }
                // Said once rather than on every card, so the line above does not read as a
                // schedule this destination has of its own (GitHub #18).
                if destinations.contains(where: \.useForBackups) {
                    Text(BackupText.scheduleIsGlobal)
                        .shelfFont(.small)
                        .foregroundStyle(ShelfColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            addRow

            if let rejection {
                Text(rejection.message)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.danger.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("That folder cannot be a destination. \(rejection.message)")
            }
        }
        .confirmationDialog(
            "Stop backing up to \(pendingRemoval?.name ?? "this destination")?",
            isPresented: .init(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove destination", role: .destructive) {
                if let destination = pendingRemoval { remove(destination) }
                pendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            // Principle 3: Shelf never deletes the user's files.
            Text("The folder on your drive is left exactly as it is, backups and all. Shelf just "
                + "stops writing to it, and keeps the history of what it already wrote there.")
        }
    }

    private var addRow: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            Text("Add:")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
            ForEach(DestinationKind.allCases, id: \.self) { kind in
                Button(kind.displayName) { add(kind) }
                    .buttonStyle(ShelfButtonStyle(height: ShelfMetrics.Height.tinyButton))
                    .accessibilityLabel("Add a \(kind.displayName.lowercased()) as a backup destination")
            }
            Spacer(minLength: 0)
        }
    }

    private func add(_ kind: DestinationKind) {
        guard let folder = FolderPicker.chooseFolder(
            title: "Choose a \(kind.displayName.lowercased())",
            message: "Shelf writes one \(DestinationLayout.storeFolderName) folder here. "
                + "Your projects are never moved or changed.",
            prompt: "Use this folder")
        else { return }

        Task {
            do {
                let support = try? ShelfDatabase.defaultFileURL()
                    .deletingLastPathComponent().path
                let context = try await model.database.destinations.policyContext(
                    applicationSupportPath: support)
                if let refused = DestinationPolicy.rejection(
                    forCandidatePath: folder.path, in: context) {
                    rejection = refused
                    return
                }
                rejection = nil
                try await model.database.destinations.add(
                    kind: kind,
                    name: folder.lastPathComponent,
                    path: folder.path)
                onChanged()
            } catch {
                rejection = .notAnAbsolutePath
            }
        }
    }

    private func remove(_ destination: DestinationRecord) {
        guard let id = destination.id else { return }
        Task {
            try? await model.database.destinations.remove(id: id)
            onChanged()
        }
    }
}

/// One destination card: icon, name, connection, capacity bar, the meta row and the schedule.
struct DestinationCard: View {
    let destination: DestinationRecord
    let status: DestinationStatus?
    let schedule: BackupSchedulePolicy
    let onRemove: () -> Void

    var body: some View {
        ShelfCard(.inset, spacing: ShelfMetrics.Spacing.m) {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                Image(systemName: symbol)
                    .foregroundStyle(ShelfColor.muted)
                    .accessibilityHidden(true)
                Text(destination.name)
                    .shelfFont(.bodyEmphasis)
                    .foregroundStyle(ShelfColor.text)
                    .lineLimit(1)
                Spacer(minLength: ShelfMetrics.Spacing.m)
                Text(connectionLabel)
                    .shelfFont(.small)
                    .foregroundStyle(connectionColour)
            }

            if let fraction = status?.fractionUsed {
                capacityBar(fraction)
            }

            HStack {
                Text(capacityText)
                    .shelfFont(.mono(.micro))
                    .foregroundStyle(ShelfColor.muted)
                Spacer(minLength: ShelfMetrics.Spacing.m)
                Text(BackupText.roles(
                    useForBackups: destination.useForBackups,
                    useForArchives: destination.useForArchives))
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
            }

            if let scheduleText = BackupText.schedule(
                schedule, useForBackups: destination.useForBackups) {
                Text(scheduleText)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(destination.path)
                .shelfFont(.mono(.micro))
                .foregroundStyle(ShelfColor.disabled)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(destination.path)
        }
        .contextMenu {
            Button("Show in Finder") { FolderPicker.revealInFinder(destination.path) }
            Divider()
            Button("Remove destination\(ShelfGlyph.ellipsis)", role: .destructive, action: onRemove)
        }
    }

    private func capacityBar(_ fraction: Double) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(ShelfColor.controlBorder)
                Capsule()
                    .fill(ShelfColor.accent)
                    .frame(width: max(0, min(1, fraction)) * proxy.size.width)
            }
        }
        .frame(height: 6)
        .accessibilityElement()
        .accessibilityLabel("Space used on \(destination.name)")
        // Issue #3 is the cautionary tale: a control with no value reads as empty to VoiceOver.
        .accessibilityValue(capacityText)
    }

    private var capacityText: String {
        BackupText.capacitySentence(
            usedBytes: status?.usedBytes,
            totalBytes: status?.probe.totalCapacityBytes,
            fractionUsed: status?.fractionUsed)
    }

    private var connectionLabel: String {
        status?.connection.label ?? "Checking\(ShelfGlyph.ellipsis)"
    }

    private var connectionColour: Color {
        guard let connection = status?.connection else { return ShelfColor.muted }
        if connection.isReady { return ShelfColor.ok.foreground }
        return connection.needsAttention ? ShelfColor.danger.foreground : ShelfColor.muted
    }

    private var symbol: String {
        switch destination.kind {
        case .external: "externaldrive"
        case .network: "externaldrive.connected.to.line.below"
        case .cloud: "folder.badge.gearshape"
        }
    }
}
