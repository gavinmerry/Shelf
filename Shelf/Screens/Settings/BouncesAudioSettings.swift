import ShelfCore
import SwiftUI

/// Settings → Bounces & audio (DESIGN.md §3.5, §7).
struct BouncesAudioSettings: View {
    let settings: SettingsModel

    @State private var devices: [AudioOutputDevice] = []
    @State private var systemDefaultName: String?
    @State private var deviceWatcher: AudioOutputDeviceWatcher?

    var body: some View {
        Group {
            Section {
                bouncesRow
            } header: {
                ShelfSectionHeader("Bounces & audio")
            }

            Section {
                outputDeviceRow
                loudnessReferenceRow
                matchLoudnessRow
            } footer: {
                SettingsCaption(
                    "Key comes from the project\(ShelfGlyph.apostrophe)s Scale Mode. "
                        + "Projects without one show no key.")
            }
        }
        .onAppear(perform: startWatchingDevices)
    }

    // MARK: - Bounces

    private var bouncesRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            ShelfSectionLabel("Bounces")
            Toggle(
                "Treat audio files in the project folder (outside Samples) as bounces",
                isOn: .constant(true))
                .disabled(true)
                .help("Shelf always does this. The library scanner has no switch for it yet.")
            SettingsNotYetNote(
                text: "Shown as it behaves today. The scanner has no option behind this yet, so "
                    + "the switch is off limits rather than silently ignored.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Audio

    private var outputDeviceRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Picker("Output device", selection: outputSelection) {
                Text(systemDefaultLabel).tag(AudioOutputSelection.systemDefault)
                ForEach(devices) { device in
                    Text(device.name).tag(AudioOutputSelection.device(uid: device.id))
                }
                if let missing = missingDeviceUID {
                    Text("Chosen device, not connected").tag(AudioOutputSelection.device(uid: missing))
                }
            }
            .pickerStyle(.menu)
            SettingsCaption(
                "Shelf plays bounces through this device. It never touches Live\(ShelfGlyph.apostrophe)s "
                    + "own audio settings.")
        }
    }

    private var loudnessReferenceRow: some View {
        Picker("Loudness reference", selection: settings.binding(
            \.loudnessReferenceLUFS, SettingsKeys.loudnessReferenceLUFS)) {
            ForEach(LoudnessReference.all) { reference in
                reference.label.tag(reference.lufs)
            }
            if let custom = customReference {
                custom.label.tag(custom.lufs)
            }
        }
        .pickerStyle(.menu)
    }

    private var matchLoudnessRow: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
            Toggle("Match loudness when A/B comparing", isOn: .constant(false))
                .disabled(true)
                .help("A/B comparison arrives in Phase 3.")
            SettingsNotYetNote(
                text: "A/B comparison between two bounces is Phase 3, so there is nothing to "
                    + "match the loudness of yet.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Devices

    private var systemDefaultLabel: String {
        guard let systemDefaultName else { return "Same as system" }
        return "Same as system (\(systemDefaultName))"
    }

    private var missingDeviceUID: String? {
        guard let uid = settings.values.outputDeviceUID,
              !devices.contains(where: { $0.id == uid })
        else { return nil }
        return uid
    }

    private var outputSelection: Binding<AudioOutputSelection> {
        let stored = settings.binding(\.outputDeviceUID, SettingsKeys.outputDeviceUID)
        return Binding(
            get: { stored.wrappedValue.map { AudioOutputSelection.device(uid: $0) } ?? .systemDefault },
            set: { stored.wrappedValue = $0.uid })
    }

    /// A stored reference that is not one of the presets still has to show, or the popup would
    /// look empty and quietly rewrite the user's choice on the next edit.
    private var customReference: LoudnessReference? {
        let value = settings.values.loudnessReferenceLUFS
        guard !LoudnessReference.all.contains(where: { $0.lufs == value }) else { return nil }
        return LoudnessReference(lufs: value, note: nil)
    }

    private func startWatchingDevices() {
        refreshDevices()
        guard deviceWatcher == nil else { return }
        deviceWatcher = AudioOutputDeviceWatcher { refreshDevices() }
    }

    private func refreshDevices() {
        devices = AudioOutputDevices.available()
        systemDefaultName = AudioOutputDevices.systemDefault()?.name
    }
}

/// The reference levels the loudness readouts compare a bounce against (DESIGN.md §7).
struct LoudnessReference: Identifiable, Hashable, Sendable {
    var lufs: Double
    var note: String?

    var id: Double { lufs }

    static let all: [LoudnessReference] = [
        LoudnessReference(lufs: -23, note: "broadcast"),
        LoudnessReference(lufs: -16, note: "podcast"),
        LoudnessReference(lufs: -14, note: "streaming"),
        LoudnessReference(lufs: -9, note: "club"),
    ]

    var label: Text {
        let value = Text("\(ShelfFormat.decimal(lufs, places: 0)) LUFS").shelfNumeric(.body)
        guard let note else { return value }
        return value + Text(" (\(note))").shelfFont(.body)
    }
}

#Preview("Bounces & audio") {
    Form {
        BouncesAudioSettings(settings: SettingsModel())
    }
    .formStyle(.grouped)
    .toggleStyle(.switch)
    .scrollContentBackground(.hidden)
    .shelfTheme()
    .frame(width: 640, height: 480)
}
