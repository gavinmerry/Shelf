import ShelfCore
import SwiftUI

/// The **Backup rules** panel (DESIGN.md §3.3).
///
/// The rules are global, not per destination. The mockup's NAS card reads "Weekly · Sun 02:00",
/// but §3.3's rules panel and §5 both describe one schedule and §9's `destination` has no
/// schedule column — so the spec wins and the card text is treated as flavour. Recorded as an
/// open question in DESIGN.md §11 and GitHub #18; per-destination schedules would be additive.
struct BackupRulesPanel: View {
    let database: ShelfDatabase

    @State private var backsUpWhenLiveQuits = true
    @State private var runsDaily = true
    @State private var copiesLibrarySamples = false
    @State private var dailyTime = BackupDailyTime.sevenInTheMorning
    @State private var retention = SnapshotRetentionPolicy.standard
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
        "daily \(retention.dailyCount) · weekly \(retention.weeklyCount) · forever"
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
    }

    private func save<Value>(_ key: SettingsKey<Value>, _ value: Value) {
        Task { try? await database.settings.setValue(value, for: key) }
    }
}
