import ShelfCore
import SwiftUI

/// Numbered markers over a waveform, and the list beneath it (DESIGN.md §7).
///
/// An overlay rather than something `WaveformView` draws, because the waveform is a `Canvas` that
/// redraws on every playback tick and these are interactive controls: a marker has to be
/// hoverable, clickable and reachable by keyboard, which a canvas stroke is not.
struct NotePinsOverlay: View {
    let pins: [NotePinRecord]
    let duration: Double
    let onSelect: (NotePinRecord) -> Void

    var body: some View {
        GeometryReader { proxy in
            ForEach(Array(pins.enumerated()), id: \.element.id) { index, pin in
                marker(number: index + 1, pin: pin)
                    .position(
                        x: position(pin, width: proxy.size.width),
                        y: ShelfMetrics.Spacing.l)
            }
        }
        .allowsHitTesting(true)
    }

    private func position(_ pin: NotePinRecord, width: CGFloat) -> CGFloat {
        guard duration > 0 else { return 0 }
        let fraction = min(max(0, pin.seconds / duration), 1)
        // Kept a marker's width inside the edges so the first and last pins stay clickable.
        return min(max(10, fraction * width), max(10, width - 10))
    }

    private func marker(number: Int, pin: NotePinRecord) -> some View {
        Button { onSelect(pin) } label: {
            Text("\(number)")
                .shelfFont(.mono(.micro))
                .foregroundStyle(ShelfColor.onAccent)
                .frame(width: 18, height: 18)
                .background(Circle().fill(ShelfColor.info.foreground))
        }
        .buttonStyle(.plain)
        .help(pin.text)
        .accessibilityLabel("Note \(number) at \(ShelfFormat.duration(pin.seconds)): \(pin.text)")
    }
}

/// The list of pins under the waveform (DESIGN.md §7: "Pins show as numbered markers and a list").
struct NotePinList: View {
    let pins: [NotePinRecord]
    let onPlay: (NotePinRecord) -> Void
    let onDelete: (NotePinRecord) -> Void

    var body: some View {
        if pins.isEmpty {
            // Names both ways in, because a plain waveform click scrubs — saying "click the
            // waveform" would promise something that does not happen (DESIGN.md §7).
            Text("Add note leaves one at the playhead, or option-click the waveform for any moment.")
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
        } else {
            VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.s) {
                ForEach(Array(pins.enumerated()), id: \.element.id) { index, pin in
                    row(number: index + 1, pin: pin)
                }
            }
        }
    }

    private func row(number: Int, pin: NotePinRecord) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ShelfMetrics.Spacing.m) {
            Text("\(number)")
                .shelfFont(.mono(.micro))
                .foregroundStyle(ShelfColor.onAccent)
                .frame(width: 18, height: 18)
                .background(Circle().fill(ShelfColor.info.foreground))
            Button(ShelfFormat.duration(pin.seconds)) { onPlay(pin) }
                .buttonStyle(.link)
                .shelfFont(.mono(.micro))
            Text(pin.text)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.text2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: ShelfMetrics.Spacing.m)
            Button {
                onDelete(pin)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(ShelfColor.muted)
            .help("Delete this note")
            .accessibilityLabel("Delete the note at \(ShelfFormat.duration(pin.seconds))")
        }
    }
}

/// The sheet that takes the text for a new pin.
struct NotePinComposer: View {
    let seconds: Double
    let onSave: (String) -> Void
    let onCancel: () -> Void

    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.l) {
            Text("Note at \(ShelfFormat.duration(seconds))")
                .shelfFont(.sectionHeading)
                .foregroundStyle(ShelfColor.text)
            TextField("What happens here?", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(3...6)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                Button("Add note") { onSave(text) }
                    .buttonStyle(ShelfButtonStyle(role: .primary))
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(ShelfMetrics.Padding.panel)
        .frame(width: 360)
        .background(ShelfColor.surface)
    }
}
