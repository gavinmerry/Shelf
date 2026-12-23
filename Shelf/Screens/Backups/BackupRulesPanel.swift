import ShelfCore
import SwiftUI

/// The **Backup rules** panel (DESIGN.md §3.3).
///
/// The rules are global, not per destination, and that is now settled rather than assumed
/// (DESIGN.md §11, GitHub #18): §3.3's rules panel and §5 both describe one schedule, §9's
/// `destination` has no schedule column and none is being added, and the mockup's "Weekly · Sun
/// 02:00" on the NAS card was flavour. Every destination card shows *this* rule instead. Per
/// destination schedules remain additive if they are ever wanted.
struct BackupRulesPanel: View {
    let database: ShelfDatabase
    /// Called after a rule is written, so the destination cards' schedule line does not sit stale
    /// while this panel shows the new one.
    var onChanged: () -> Void = {}

    @State private var backsUpWhenLiveQuits = true
    @State private var runsDaily = true
    @State private var copiesLibrarySamples = false
    @State private var dailyTime = BackupDailyTime.sevenInTheMorning
    @State private var retention = SnapshotRetentionPolicy.standard
    /// Mirrors `retention.tail` so the picker has something to bind to. Kept separate rather than
    /// binding through the policy, because `SnapshotRetentionPolicy` is immutable by design — its
    /// initialiser is what clamps the counts.
    @State private var retentionTail = SnapshotRetentionTail.keepEverything
    @State private var hasLoaded = false

    var body: some View {
        ShelfPanel("Backup rules") {
            Toggle("Back up when Live quits", isOn: $backsUpWhenLiveQuits)
                .onChange(of: backsUpWhenLiveQuits) { _, new in
                    save(BackupSettingsKeys.backUpWhenLiveQuits, new)
                }

            Toggle("Daily at \(dailyTime.description) (changed projects only)", isOn: $runsDaily)
                .onChange(of: runsDaily) { _, new in
                    save(BackupSettingsKeys.runsDaily, new)
                }

            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.xs) {
                Toggle("Also copy library samples into snapshots", isOn: $copiesLibrarySamples)
                    .onChange(of: copiesLibrarySamples) { _, new in
                        save(BackupSettingsKeys.copiesLibrarySamples, new)
                    }
                Text("Off if your sample folders are already backed up or synced elsewhere.")
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(ShelfColor.hairline)

            HStack(alignment: .firstTextBaseline) {
                Text("Keep snapshots")
                    .shelfFont(.body)
                    .foregroundStyle(ShelfColor.text)
                Spacer(minLength: ShelfMetrics.Spacing.m)
                Text(retentionText)
                    .shelfFont(.mono(.micro))
                    .foregroundStyle(ShelfColor.text2)
            }

            // What happens past the two windows is a choice, not a given (GitHub #25). The picker
            // is here rather than in Settings because this panel is already where the windows are
            // described, and a retention rule split across two screens is how they drift apart.
            Picker("Older than that", selection: $retentionTail) {
                ForEach(SnapshotRetentionTail.allCases, id: \.self) { tail in
                    Text(tail.title).tag(tail)
                }
            }
            .pickerStyle(.radioGroup)
            .onChange(of: retentionTail) { _, new in
                let updated = SnapshotRetentionPolicy(
                    dailyCount: retention.dailyCount,
                    weeklyCount: retention.weeklyCount,
                    tail: new)
                retention = updated
                save(BackupSettingsKeys.retention, updated)
            }

            Text(retentionTail.explanation)
                .shelfFont(.small)
                .foregroundStyle(
                    // The destructive choice says so in the warning colour. Principle 7 keeps red
                    // for missing samples and plugins, so this is amber: it is a consequence worth
                    // reading before choosing, not something that has gone wrong.
                    retentionTail == .monthly ? ShelfColor.warning.foreground : ShelfColor.muted)
                .fixedSize(horizontal: false, vertical: true)

            Text(BackupText.deduplicationNote)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .toggleStyle(.checkbox)
        .task {
            guard !hasLoaded else { return }
            hasLoaded = true
            await load()
        }
    }

    private var retentionText: String {
        BackupText.retentionSummary(
            SnapshotRetentionPolicy(
                dailyCount: retention.dailyCount,
                weeklyCount: retention.weeklyCount,
                tail: retentionTail))
    }

    private func load() async {
        let settings = database.settings
        backsUpWhenLiveQuits =
            (try? await settings.value(for: BackupSettingsKeys.backUpWhenLiveQuits)) ?? true
        runsDaily = (try? await settings.value(for: BackupSettingsKeys.runsDaily)) ?? true
        copiesLibrarySamples =
            (try? await settings.value(for: BackupSettingsKeys.copiesLibrarySamples)) ?? false
        if let time = try? await settings.value(for: BackupSettingsKeys.dailyTime) {
            dailyTime = time
        }
        if let policy = try? await settings.value(for: BackupSettingsKeys.retention) {
            retention = policy
        }
        retentionTail = retention.tail
    }

    /// Writes the key, then tells the screen so the destination cards' schedule line follows.
    ///
    /// The write is skipped when the value already is what is stored. `onChange` also fires when
    /// `load` puts a stored value into a toggle that was showing the default, and reloading the
    /// whole screen for a rule nobody touched would re-probe every destination — which can mean
    /// waiting out a dead network mount.
    private func save<Value: Equatable>(_ key: SettingsKey<Value>, _ value: Value) {
        Task {
            let stored = try? await database.settings.value(for: key)
            guard stored != value else { return }
            try? await database.settings.setValue(value, for: key)
            onChanged()
        }
    }
}
