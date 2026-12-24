import SwiftUI

enum WaveformScrubPhase: Equatable, Sendable {
    case began
    case changed
    /// The fraction delivered with `.ended` is authoritative: an accessibility adjustment sends
    /// only this phase, with no `.began` before it.
    case ended
}

/// A loop region drawn over the waveform, as fractions of the file (GitHub #9).
struct WaveformLoop: Equatable, Sendable {
    var fractions: ClosedRange<Double>
    /// False when a region is set but the loop toggle is off. Drawn faintly rather than hidden:
    /// the region is remembered and comes back when loop is switched on, and a stripe that vanished
    /// would look like the selection was thrown away.
    var isActive: Bool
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
    /// Whether the transport is running, so the playhead can keep moving between position
    /// samples instead of waiting for the next one (GitHub #4).
    var isPlaying: Bool = false
    var onScrub: (WaveformScrubPhase, Double) -> Void = { _, _ in }
    /// Option-click, as a 0…1 fraction of the file. Note pins use it (DESIGN.md §7, GitHub #46).
    ///
    /// A plain click scrubs, which Phase 1 established and people will already expect, so pinning
    /// takes the modifier. The default does nothing, so every other waveform in the app — the
    /// player bar, the Library row thumbnails — is unaffected.
    var onOptionClick: ((Double) -> Void)?
    /// The region to loop, when there is one (GitHub #9).
    var loop: WaveformLoop?
    /// Shift-drag, as the two ends of the drag in fractions of the file, in the order dragged.
    ///
    /// Shift because the two unmodified gestures are taken: a plain drag scrubs and option-click
    /// pins a note. It is also what a timeline in a DAW does, so it is the one people will try.
    var onSelectLoop: ((Double, Double) -> Void)?

    @State private var isDragging = false
    /// The region being dragged out right now, so it can be seen growing. Fractions in drag order,
    /// which may be backwards; `LoopRegion` is what sorts them out.
    @State private var pendingLoop: ClosedRange<Double>?
    /// When `progress` last changed, so the time since can be added to it. Nil until the first
    /// sample arrives.
    @State private var sampledAt: Date?

    var body: some View {
        GeometryReader { proxy in
            // Redrawn with the display rather than with the position samples. `BouncePlayer`
            // polls `engine.currentTime` at 30Hz, which neither divides into the refresh rate nor
            // aligns with it, so motion driven straight off those samples beats against the
            // display. `.animation` ticks once per frame and pauses itself when nothing is
            // playing, so a parked transport costs nothing.
            TimelineView(.animation(paused: !isPlaying || isDragging)) { timeline in
                Canvas(opaque: false, rendersAsynchronously: false) { context, size in
                    draw(
                        &context,
                        size: size,
                        progress: shownProgress(at: timeline.date),
                        loop: shownLoop)
                }
            }
            .contentShape(Rectangle())
            // Option-click first: a modified tap would otherwise be swallowed by the drag gesture,
            // which takes any click at all. `.modifiers` means it only fires when option is held,
            // so unmodified clicks fall through to scrubbing untouched.
            .gesture(
                optionClickGesture(width: proxy.size.width),
                including: isInteractive && onOptionClick != nil ? .all : .none)
            // Before the plain drag, which takes anything: a modified drag reaching that one first
            // would scrub instead of selecting.
            .gesture(
                loopSelectGesture(width: proxy.size.width),
                including: isInteractive && onSelectLoop != nil ? .all : .none)
            .gesture(scrubGesture(width: proxy.size.width), including: isInteractive ? .all : .none)
        }
        .frame(height: style.height)
        .padding(.horizontal, style.horizontalInset)
        .frame(maxWidth: .infinity)
        .shelfSurface(style.surface)
        .accessibilityElement()
        .accessibilityLabel("Waveform")
        .accessibilityValue(ShelfFormat.elapsed(progress * duration, of: duration))
        // The anchor for extrapolation. Reset on every sample, so the estimate is only ever
        // extended from the newest real position and can never drift away from it.
        .onChange(of: progress) { _, _ in sampledAt = Date() }
        .onChange(of: isPlaying) { _, _ in sampledAt = Date() }
        .accessibilityAdjustableAction(adjust)
    }

    private func shownProgress(at date: Date) -> Double {
        guard isPlaying, !isDragging, duration > 0, let sampledAt else { return progress }
        return WaveformPlayhead.extrapolated(
            from: progress,
            duration: duration,
            elapsed: date.timeIntervalSince(sampledAt))
    }

    /// The drag in progress wins over the stored region, so the stripe follows the pointer.
    private var shownLoop: WaveformLoop? {
        if let pendingLoop { return WaveformLoop(fractions: pendingLoop, isActive: true) }
        return loop
    }

    private func draw(
        _ context: inout GraphicsContext,
        size: CGSize,
        progress: Double,
        loop: WaveformLoop?
    ) {
        guard let envelope, !envelope.isEmpty, size.width > 0, size.height > 0 else { return }

        let slot = style.barWidth + style.barSpacing
        let count = max(1, Int((size.width + style.barSpacing) / slot))
        let stride = (size.width + style.barSpacing) / Double(count)
        let barWidth = max(1, stride - style.barSpacing)
        let midY = size.height / 2

        // Behind the bars rather than over them: a wash on top would mute the peaks, and the
        // region is context for the waveform, not a thing in front of it.
        if let loop { fill(loop, in: &context, size: size) }

        var bars = Path()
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
            bars.addPath(Path(roundedRect: rect, cornerRadius: style.barCornerRadius))
        }

        // One path, drawn twice: unplayed underneath, played over it clipped to the playhead
        // (GitHub #4). Sorting whole bars into two paths by their midpoint meant the colour split
        // could only land on a bar boundary, so it moved in `barWidth + barSpacing` jumps — 4pt in
        // the player bar — however often the position updated. Clipping puts the boundary at a
        // real x, so the bar under the playhead is part one colour and part the other and the
        // split is continuous.
        context.fill(bars, with: .color(ShelfColor.waveformUnplayed))
        if progress > 0 {
            context.drawLayer { layer in
                layer.clip(to: Path(CGRect(
                    x: 0, y: 0, width: progress * size.width, height: size.height)))
                layer.fill(bars, with: .color(ShelfColor.waveformPlayed))
            }
        }

        if style.showsPlayhead, progress > 0 {
            let x = min(size.width - 2, max(0, progress * size.width - 1))
            context.fill(
                Path(CGRect(x: x, y: 0, width: 2, height: size.height)),
                with: .color(ShelfColor.waveformPlayhead)
            )
        }
    }

    /// A tinted span with brighter edges, so a region reads as a region even when it is narrow
    /// enough that the tint alone would be a hairline.
    ///
    /// Derived from the accent rather than given a palette entry of its own: the mockup draws no
    /// loop region, so there is no colour to copy, and an opacity of the accent cannot drift out of
    /// step with a repaint of the theme.
    private func fill(_ loop: WaveformLoop, in context: inout GraphicsContext, size: CGSize) {
        let x = loop.fractions.lowerBound * size.width
        let width = max(1, (loop.fractions.upperBound - loop.fractions.lowerBound) * size.width)
        let span = CGRect(x: x, y: 0, width: width, height: size.height)
        let strength = loop.isActive ? 1.0 : 0.4

        context.fill(
            Path(span),
            with: .color(ShelfColor.accent.opacity(0.12 * strength)))
        for edge in [x, x + width] {
            context.fill(
                Path(CGRect(x: min(size.width - 1, max(0, edge - 0.5)), y: 0, width: 1, height: size.height)),
                with: .color(ShelfColor.accent.opacity(0.55 * strength)))
        }
    }

    /// Shift-drag selects a region to loop. `minimumDistance` is 2 rather than 0 so a shift-click
    /// that does not move is not reported as a zero-length drag at all.
    private func loopSelectGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .modifiers(.shift)
            .onChanged { value in pendingLoop = span(of: value, width: width) }
            .onEnded { value in
                let span = span(of: value, width: width)
                pendingLoop = nil
                onSelectLoop?(span.lowerBound, span.upperBound)
            }
    }

    /// A drag's two ends as a range, in order. Sorted here rather than anywhere downstream because
    /// `ClosedRange` traps on `lower > upper`, and dragging right to left is as ordinary as the
    /// other way round.
    private func span(of value: DragGesture.Value, width: CGFloat) -> ClosedRange<Double> {
        let from = fraction(at: value.startLocation.x, width: width)
        let to = fraction(at: value.location.x, width: width)
        return min(from, to)...max(from, to)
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

/// Where to draw the playhead between two position samples (GitHub #4).
///
/// `BouncePlayer` polls `engine.currentTime` 30 times a second. Drawn straight from those samples
/// the playhead advances in 33ms hops that neither divide into nor align with the display refresh,
/// which is what reads as stepping. Between samples the position is therefore estimated rather
/// than held.
///
/// Its own type because it is arithmetic, and arithmetic inside a `Canvas` closure is arithmetic no
/// test can reach.
enum WaveformPlayhead {
    /// `BouncePlayer.startPositionUpdates` polls every 33ms.
    static let sampleInterval: TimeInterval = 1.0 / 30.0

    /// How far past a sample the estimate may run before it stops and waits.
    ///
    /// Two samples' worth, so an ordinary late sample is covered and a stopped clock is not:
    /// paused in the debugger, a stalled engine, a `BouncePlayer` that stopped polling without
    /// clearing `isPlaying`, and the playhead creeps 66ms and parks rather than sliding away on
    /// its own to the end of a file that is not playing.
    static let maximumExtrapolation: TimeInterval = sampleInterval * 2

    /// `sampled` carried forward by `elapsed` seconds of wall clock.
    ///
    /// Playback advances one second of audio per second of wall clock, so no rate is needed from
    /// the engine. Clamped at both ends: never behind the sample it started from (a negative
    /// `elapsed` from a clock adjustment must not drag the playhead backwards), never past the end
    /// of the file, never further than `maximumExtrapolation`.
    static func extrapolated(
        from sampled: Double,
        duration: TimeInterval,
        elapsed: TimeInterval
    ) -> Double {
        guard duration > 0 else { return sampled }
        let advance = min(max(0, elapsed), maximumExtrapolation)
        return min(1, max(0, sampled) + advance / duration)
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
