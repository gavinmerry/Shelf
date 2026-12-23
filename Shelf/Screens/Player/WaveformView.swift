import SwiftUI

enum WaveformScrubPhase: Equatable, Sendable {
    case began
    case changed
    /// The fraction delivered with `.ended` is authoritative: an accessibility adjustment sends
    /// only this phase, with no `.began` before it.
    case ended
}

/// The two sizes the mockup draws: the 44pt strip in the player bar and the 120pt panel on the
/// project page.
struct WaveformStyle: Equatable, Sendable {
    var height: CGFloat
    var barWidth: CGFloat
    var barSpacing: CGFloat
    var barCornerRadius: CGFloat
    var minimumBarHeight: CGFloat
    var horizontalInset: CGFloat
    var surface: ShelfSurface
    var showsPlayhead: Bool

    /// Player bar (DESIGN.md §3.1): no background, no playhead line — the accent/grey split is
    /// the position indicator, as drawn.
    static let compact = WaveformStyle(
        height: 44,
        barWidth: 2,
        barSpacing: 2,
        barCornerRadius: 1,
        minimumBarHeight: 2,
        horizontalInset: 0,
        surface: .plain,
        showsPlayhead: false
    )

    /// Project page (DESIGN.md §3.2): sunken `#131417` surface, 8pt inset, 2pt playhead.
    static let large = WaveformStyle(
        height: 120,
        barWidth: 3,
        barSpacing: 2,
        barCornerRadius: 1,
        minimumBarHeight: 2,
        horizontalInset: 8,
        surface: .sunken,
        showsPlayhead: true
    )
}

/// The cached peaks drawn as one `Canvas`.
///
/// Three things keep it smooth while playing: the peaks live behind a reference (`WaveformEnvelope`)
/// so position changes do not diff an array; the bar loop reads that array in place and allocates
/// nothing; and the bar count follows the view's width, never the file's length, so a ten-minute
/// bounce draws the same ~200 rectangles as a thirty-second one.
struct WaveformView: View {
    let envelope: WaveformEnvelope?
    /// 0…1.
    let progress: Double
    var duration: TimeInterval = 0
    var style: WaveformStyle = .compact
    var isInteractive: Bool = true
    var onScrub: (WaveformScrubPhase, Double) -> Void = { _, _ in }
    /// Option-click, as a 0…1 fraction of the file. Note pins use it (DESIGN.md §7, GitHub #46).
    ///
    /// A plain click scrubs, which Phase 1 established and people will already expect, so pinning
    /// takes the modifier. The default does nothing, so every other waveform in the app — the
    /// player bar, the Library row thumbnails — is unaffected.
    var onOptionClick: ((Double) -> Void)?

    @State private var isDragging = false

    var body: some View {
        GeometryReader { proxy in
            Canvas(opaque: false, rendersAsynchronously: false) { context, size in
                draw(&context, size: size)
            }
            .contentShape(Rectangle())
            // Option-click first: a modified tap would otherwise be swallowed by the drag gesture,
            // which takes any click at all. `.modifiers` means it only fires when option is held,
            // so unmodified clicks fall through to scrubbing untouched.
            .gesture(
                optionClickGesture(width: proxy.size.width),
                including: isInteractive && onOptionClick != nil ? .all : .none)
            .gesture(scrubGesture(width: proxy.size.width), including: isInteractive ? .all : .none)
        }
        .frame(height: style.height)
        .padding(.horizontal, style.horizontalInset)
        .frame(maxWidth: .infinity)
        .shelfSurface(style.surface)
        .accessibilityElement()
        .accessibilityLabel("Waveform")
        .accessibilityValue(ShelfFormat.elapsed(progress * duration, of: duration))
        .accessibilityAdjustableAction(adjust)
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        guard let envelope, !envelope.isEmpty, size.width > 0, size.height > 0 else { return }

        let slot = style.barWidth + style.barSpacing
        let count = max(1, Int((size.width + style.barSpacing) / slot))
        let stride = (size.width + style.barSpacing) / Double(count)
        let barWidth = max(1, stride - style.barSpacing)
        let midY = size.height / 2

        var played = Path()
        var unplayed = Path()
        for index in 0..<count {
            let start = Double(index) / Double(count)
            let end = Double(index + 1) / Double(count)
            let magnitude = CGFloat(envelope.magnitude(from: start, to: end))
            let height = max(style.minimumBarHeight, magnitude * size.height)
            let rect = CGRect(
                x: Double(index) * stride,
                y: midY - height / 2,
                width: barWidth,
                height: height
            )
            let bar = Path(roundedRect: rect, cornerRadius: style.barCornerRadius)
            if (start + end) / 2 <= progress {
                played.addPath(bar)
            } else {
                unplayed.addPath(bar)
            }
        }

        context.fill(unplayed, with: .color(ShelfColor.waveformUnplayed))
        context.fill(played, with: .color(ShelfColor.waveformPlayed))

        if style.showsPlayhead, progress > 0 {
            let x = min(size.width - 2, max(0, progress * size.width - 1))
            context.fill(
                Path(CGRect(x: x, y: 0, width: 2, height: size.height)),
                with: .color(ShelfColor.waveformPlayhead)
            )
        }
    }

    /// Option-click, reported as a fraction. `SpatialTapGesture` carries the location a plain
    /// `TapGesture` does not, which is the whole point: a pin lands where the pointer was, not at
    /// the playhead.
    private func optionClickGesture(width: CGFloat) -> some Gesture {
        SpatialTapGesture()
            .modifiers(.option)
            .onEnded { value in
                onOptionClick?(fraction(at: value.location.x, width: width))
            }
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let fraction = fraction(at: value.location.x, width: width)
                if !isDragging {
                    isDragging = true
                    onScrub(.began, fraction)
                }
                onScrub(.changed, fraction)
            }
            .onEnded { value in
                let fraction = fraction(at: value.location.x, width: width)
                if !isDragging { onScrub(.began, fraction) }
                isDragging = false
                onScrub(.ended, fraction)
            }
    }

    private func fraction(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return min(1, max(0, x / width))
    }

    /// VoiceOver seeks in five-second steps, or in tenths when the duration is unknown.
    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        guard isInteractive else { return }
        let step = duration > 0 ? 5 / duration : 0.1
        let target = direction == .increment
            ? min(1, progress + step)
            : max(0, progress - step)
        onScrub(.ended, target)
    }
}

/// The five monospaced timestamps under the large waveform: `0:00 … 6:12`.
struct WaveformRuler: View {
    let duration: TimeInterval
    var markerCount: Int = 5

    var body: some View {
        let count = max(2, markerCount)
        HStack(spacing: ShelfMetrics.Spacing.m) {
            ForEach(0..<count, id: \.self) { index in
                Text(ShelfFormat.duration(duration * Double(index) / Double(count - 1)))
                    .shelfNumeric(.micro)
                    .foregroundStyle(ShelfColor.muted)
                if index < count - 1 { Spacer(minLength: 0) }
            }
        }
        .accessibilityHidden(true)
    }
}

#Preview("Waveform") {
    WaveformPreviewHarness()
        .shelfTheme()
        .frame(width: 720, height: 420)
}

private struct WaveformPreviewHarness: View {
    @State private var progress = 0.36
    private let envelope = PlayerPreviewData.envelope()

    var body: some View {
        VStack(alignment: .leading, spacing: ShelfMetrics.Spacing.group) {
            ShelfSectionLabel("Compact (player bar)")
            WaveformView(envelope: envelope, progress: progress, duration: envelope.duration) { _, fraction in
                progress = fraction
            }

            ShelfSectionLabel("Large (project page)")
            VStack(spacing: ShelfMetrics.Spacing.s) {
                WaveformView(
                    envelope: envelope,
                    progress: progress,
                    duration: envelope.duration,
                    style: .large
                ) { _, fraction in
                    progress = fraction
                }
                WaveformRuler(duration: envelope.duration)
            }

            ShelfSectionLabel("Nothing loaded")
            WaveformView(envelope: nil, progress: 0, style: .large, isInteractive: false)

            Slider(value: $progress, in: 0...1)
        }
        .padding(ShelfMetrics.Padding.screen)
    }
}
