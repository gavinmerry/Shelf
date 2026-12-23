import ShelfCore
import SwiftUI

/// Numbered markers over a waveform, and the list beneath it (DESIGN.md §7).
///
/// An overlay rather than something `WaveformView` draws, because the waveform is a `Canvas` that
/// redraws on every playback tick and these are interactive controls: a marker has to be
/// hoverable, clickable and reachable by keyboard, which a canvas stroke is not.
/// Which row each marker sits on, so two notes close together do not land on top of each other
/// (GitHub #56).
///
/// A marker is a `Button`; two overlapping ones means the one drawn second takes the clicks for
/// both and the other is unreachable by mouse. The list underneath always shows every pin, so
/// nothing was ever *lost* — but the markers stopped being a trustworthy way in.
///
/// **Staggered, not nudged.** Moving a colliding marker sideways would put it somewhere other than
/// its own timestamp, which is the one thing a pin is for. Stepping down a row keeps every marker
/// exactly where it belongs and costs only vertical space above the waveform.
enum NotePinLayout {
    /// A marker is 18pt; this leaves a little air so two adjacent ones read as separate.
    static let minimumSpacing: CGFloat = 22
    static let rowHeight: CGFloat = 20

    /// Row index per position, in the order given — which is playback order, because the store
    /// sorts by time.
    ///
    /// Each marker takes the topmost row whose last marker is far enough to its left. That keeps
    /// the common case on row 0 and only grows downward where notes actually cluster, rather than
    /// reserving space for a worst case that usually does not happen.
    static func rows(
        forPositions positions: [CGFloat],
        minimumSpacing: CGFloat = NotePinLayout.minimumSpacing
    ) -> [Int] {
        // The rightmost x already placed on each row. Index is the row number.
        var lastOnRow: [CGFloat] = []
        var rows: [Int] = []
        rows.reserveCapacity(positions.count)

        for x in positions {
            if let row = lastOnRow.firstIndex(where: { x - $0 >= minimumSpacing }) {
                lastOnRow[row] = x
                rows.append(row)
            } else {
                lastOnRow.append(x)
                rows.append(lastOnRow.count - 1)
            }
        }
        return rows
    }
}

struct NotePinsOverlay: View {
    let pins: [NotePinRecord]
    let duration: Double
    let onSelect: (NotePinRecord) -> Void

    var body: some View {
        GeometryReader { proxy in
            let xs = pins.map { position($0, width: proxy.size.width) }
            let rows = NotePinLayout.rows(forPositions: xs)
            ForEach(Array(pins.enumerated()), id: \.element.id) { index, pin in
                marker(number: index + 1, pin: pin)
                    .position(
                        x: xs[index],
                        // Colliding markers step down a row rather than stacking on top of each
                        // other (GitHub #56). Each one stays at its own timestamp, which is the
                        // point of a pin — nudging them apart horizontally would be a lie.
                        y: ShelfMetrics.Spacing.l
                            + CGFloat(rows[index]) * NotePinLayout.rowHeight)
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
