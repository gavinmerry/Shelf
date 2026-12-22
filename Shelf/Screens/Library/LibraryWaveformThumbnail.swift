import ShelfCore
import SwiftUI

/// The waveform preview in a Library row: a 120×28 sketch of the project's newest bounce, so a
/// project is recognisable at a glance (DESIGN.md §3.1).
///
/// One `Canvas` per row, never a view per bar, and the peaks arrive already downsampled — a row
/// holds about forty magnitudes, not the two thousand buckets the analysis stored. The colour is
/// the player bar's unplayed grey so the two read as the same waveform.
struct LibraryWaveformThumbnail: View {
    /// nil when there is nothing stored to draw. Nothing is then drawn and no accessibility
    /// element is published, so "not analysed yet" is silence rather than a spinner that cannot
    /// resolve.
    let envelope: WaveformEnvelope?
    let projectName: String

    static let size = CGSize(width: 120, height: 28)

    private let barWidth: CGFloat = 2
    private let barSpacing: CGFloat = 1
    private let minimumBarHeight: CGFloat = 1

    var body: some View {
        if let envelope, !envelope.isEmpty {
            Canvas(opaque: false, rendersAsynchronously: false) { context, size in
                draw(envelope, into: &context, size: size)
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .accessibilityElement()
            .accessibilityLabel("Waveform preview for \(projectName)")
        } else {
            Color.clear
                .frame(width: Self.size.width, height: Self.size.height)
                .accessibilityHidden(true)
        }
    }

    private func draw(_ envelope: WaveformEnvelope, into context: inout GraphicsContext, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }

        let slot = barWidth + barSpacing
        let count = max(1, Int((size.width + barSpacing) / slot))
        let step = (size.width + barSpacing) / Double(count)
        let width = max(1, step - barSpacing)
        let midY = size.height / 2

        var bars = Path()
        for index in 0..<count {
            let start = Double(index) / Double(count)
            let end = Double(index + 1) / Double(count)
            let magnitude = CGFloat(envelope.magnitude(from: start, to: end))
            let height = max(minimumBarHeight, magnitude * size.height)
            bars.addRect(
                CGRect(
                    x: Double(index) * step,
                    y: midY - height / 2,
                    width: width,
                    height: height))
        }
        context.fill(bars, with: .color(ShelfColor.waveformUnplayed))
    }
}

#Preview("Library waveform thumbnail") {
    VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.l) {
        LibraryWaveformThumbnail(
            envelope: PlayerPreviewData.envelope(),
            projectName: "Night Bus Home")
        LibraryWaveformThumbnail(envelope: nil, projectName: "Not analysed yet")
    }
    .padding(ShelfMetrics.Padding.screen)
    .shelfTheme()
}
