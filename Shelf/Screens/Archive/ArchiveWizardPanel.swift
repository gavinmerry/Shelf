import ShelfCore
import ShelfPlatform
import SwiftUI

/// The five-step wizard for the project at the front of the queue (DESIGN.md §3.6, §6).
///
/// Step 1 runs for real as soon as the panel appears — it only reads the database. The run itself
/// is explicit: nothing is staged, zipped, copied or binned until the button is pressed.
struct ArchiveWizardPanel: View {
    let candidate: ArchiveCandidate

    @Environment(AppModel.self) private var model
    @State private var check: ArchiveCheck?
    @State private var options = ArchiveCollectOptions()
    @State private var originalChoice = ArchiveAfterwards.OriginalChoice.keep
    @State private var listeningFormat = ArchiveAfterwards.ListeningFormat.default
    @State private var progress: ArchiveRunner.Progress?
    @State private var failure: String?
    @State private var isRunning = false
    @State private var destinations: [DestinationRecord] = []
    @State private var collectReport: ArchiveCollectReport?

    /// What step 1's answer depends on. The options are in here because the check is scoped to the
    /// sets the archive will contain (GitHub #45): turning on "include Live's auto-backups" can
    /// take a project from "all good" to five more missing samples, and a check that ran once when
    /// the panel appeared would still be showing the old answer.
    private struct CheckKey: Equatable {
        var projectID: Int64
        var options: ArchiveCollectOptions
    }

    var body: some View {
        ShelfPanel(candidate.name, subtitle: "Archiving 1 of \(1)") {
            step(1, "Check") { checkStep }
            step(2, "Collect all samples") { collectStep }
            step(3, "Zip it up") { zipStep }
            step(4, "Copy and verify") { copyStep }
            step(5, "Afterwards") { afterwardsStep }

            if let failure {
                Text(failure)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.danger.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            runRow
        }
        .task(id: CheckKey(projectID: candidate.projectID, options: options)) { await load() }
    }

    // MARK: - Steps

    @ViewBuilder
    private func step<Content: View>(
        _ number: Int,
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            HStack(spacing: ShelfMetrics.Spacing.m) {
                Text("\(number)")
                    .shelfFont(.mono(.micro))
                    .foregroundStyle(ShelfColor.muted)
                    .frame(width: 18)
                Text(title)
                    .shelfFont(.bodyEmphasis)
                    .foregroundStyle(ShelfColor.text)
            }
            content()
                .padding(.leading, 18 + ShelfMetrics.Spacing.m)
        }
    }

    @ViewBuilder
    private var checkStep: some View {
        if let check {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
                HStack(spacing: ShelfMetrics.Spacing.xl) {
                    fact("Samples", check.summary, isBad: !check.canArchive)
                    fact("Sets", "\(check.setCount)")
                    fact("Saved in", check.liveVersion.map { "Live \($0)" } ?? "not recorded")
                }
                if !check.canArchive {
                    // §6.1 blocks on a missing sample: an archive is only worth having if it
                    // opens with everything in it.
                    Text("Find these in Live first: "
                        + check.missingSampleNames.prefix(3).joined(separator: ", ")
                        + (check.missingSampleNames.count > 3
                            ? " and \(check.missingSampleNames.count - 3) more" : ""))
                        .shelfFont(.small)
                        .foregroundStyle(ShelfColor.danger.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            Text("Checking\(ShelfGlyph.ellipsis)")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        }
    }

    private var collectStep: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
            Text("Shelf copies the project, pulls every referenced sample into its Samples folder "
                + "and repoints the set. Your sample library and the original project stay exactly "
                + "as they are.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Include samples from Live's Core Library and Packs",
                   isOn: $options.includesCoreLibraryAndPackSamples)
            Toggle("Include all set versions", isOn: $options.includesAllSetVersions)
            Toggle("Include Live's auto-backups", isOn: $options.includesLiveBackupFolder)
            sizeMismatches
        }
        .toggleStyle(.checkbox)
        .shelfFont(.small)
    }

    /// Collected samples whose bytes are not the size the set recorded (GitHub #43).
    ///
    /// Shown only after a run, because that is when collect has something to say, and shown in
    /// `info` rather than `warning` because it does not block and usually is not a fault: a sample
    /// re-downloaded from Splice makes a stale `OriginalFileSize` disagree with an archive that is
    /// entirely correct (principle 7 — quiet by default).
    @ViewBuilder
    private var sizeMismatches: some View {
        if let report = collectReport,
           let headline = ArchiveText.sizeMismatchHeadline(report.sizeMismatches) {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
                Text(headline)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.info.foreground)
                Text(ArchiveText.sizeMismatchExplanation)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(
                    report.sizeMismatches.prefix(ArchiveText.sizeMismatchListLimit),
                    id: \.self
                ) { mismatch in
                    Text(ArchiveText.sizeMismatchLine(mismatch))
                        .shelfFont(.mono(.micro))
                        .foregroundStyle(ShelfColor.text2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(mismatch.relativePath)
                }
                if let overflow = ArchiveText.sizeMismatchOverflow(report.sizeMismatches) {
                    Text(overflow)
                        .shelfFont(.mono(.micro))
                        .foregroundStyle(ShelfColor.muted)
                }
            }
            .padding(.top, ShelfMetrics.Spacing.xs)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(headline). \(ArchiveText.sizeMismatchExplanation)")
        }
    }

    private var zipStep: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
            Text(ArchiveZipName.make(
                projectName: candidate.name, archivedOn: Date(), timeZone: .current))
                .shelfFont(.mono(.small))
                .foregroundStyle(ShelfColor.text2)
            Text("The zip also holds \(ArchiveManifestText.fileName): the Live version, every "
                + "plugin and its version, your notes and tags, and a checksum for each file. "
                + "Plugins can't be zipped, so that is your list of what to install on a new Mac.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var copyStep: some View {
        if destinations.isEmpty {
            Text("No destination is marked for archives. Add one on Backups & health.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.warning.foreground)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
                ForEach(destinations) { destination in
                    Text("\(destination.kind.displayName) · \(destination.name)")
                        .shelfFont(.small)
                        .foregroundStyle(ShelfColor.text2)
                }
                Text("After copying, Shelf re-reads each copy, checks it against its checksum and "
                    + "test-opens it to make sure every sample resolves inside the zip.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var afterwardsStep: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
            Picker("", selection: $originalChoice) {
                ForEach(ArchiveAfterwards.OriginalChoice.allCases, id: \.self) { choice in
                    Text(choice.label).tag(choice)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text("The original is only moved once every copy has verified. It goes to the Bin, "
                + "not to a delete, so it is recoverable until you empty it.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text("Keep a listening copy on this Mac: \(listeningFormat.label)")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.text2)
        }
    }

    private func fact(_ label: String, _ value: String, isBad: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased())
                .shelfFont(.sectionLabel)
                .foregroundStyle(ShelfColor.muted)
            Text(value)
                .shelfFont(.mono(.small))
                .foregroundStyle(isBad ? ShelfColor.danger.foreground : ShelfColor.text)
        }
    }

    // MARK: - Running

    private var runRow: some View {
        HStack(spacing: ShelfMetrics.Spacing.m) {
            if let progress {
                Text("\(progress.step.title): \(progress.detail)")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: ShelfMetrics.Spacing.m)
            Button("Archive \(candidate.name)") { Task { await run() } }
                .buttonStyle(ShelfButtonStyle(role: .primary))
                .disabled(!canRun)
        }
    }

    private var canRun: Bool {
        !isRunning && (check?.canArchive ?? false) && !destinations.isEmpty
    }

    private func load() async {
        failure = nil
        check = nil
        // The options changed, so last run's report describes a different archive.
        collectReport = nil
        do {
            destinations = try await model.database.destinations.destinationsForArchives()
            check = try await runner().check(projectID: candidate.projectID)
        } catch {
            failure = String(describing: error)
        }
    }

    private func runner() -> ArchiveRunner {
        ArchiveRunner(
            database: model.database,
            collector: ArchiveCollector(options: options),
            zip: DittoZipArchiver())
    }

    private func run() async {
        isRunning = true
        failure = nil
        defer { isRunning = false }
        do {
            let stagingRoot = try ArchiveCollector.defaultStagingRoot()
            let folder = URL(fileURLWithPath: candidate.folderPath, isDirectory: true)
            let name = candidate.name
            let liveVersion = check?.liveVersion
            let result = try await runner().run(
                projectID: candidate.projectID,
                projectFolder: folder,
                destinations: destinations,
                stagingRoot: stagingRoot,
                manifest: { report in
                    ArchiveManifest(
                        projectName: name,
                        archivedOn: Date(),
                        timeZone: .current,
                        liveVersion: liveVersion,
                        sets: [],
                        plugins: [],
                        notes: "",
                        tags: [],
                        rating: nil,
                        sizes: .init(
                            projectBytes: report.projectBytes,
                            librarySampleBytes: report.collectedBytes,
                            coreLibraryBytes: 0),
                        files: [])
                },
                originalChoice: originalChoice,
                progress: { step in Task { @MainActor in progress = step } })
            collectReport = result.collectReport
        } catch {
            failure = String(describing: error)
        }
    }
}
