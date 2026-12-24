import Foundation
import SwiftUI
import Testing
@testable import Shelf

/// That the played/unplayed split lands where the playhead is, not on the nearest bar (GitHub #4).
///
/// Rendered rather than computed, because this is a drawing bug and the arithmetic that caused it
/// was `if (start + end) / 2 <= progress` — a per-bar decision with no intermediate value to
/// assert. Each bar was wholly one colour or the other, so the boundary could only sit on a bar
/// edge: the split did not move at all for a bar's width of playback and then jumped the whole
/// width at once. In the player bar that is a 4pt hop roughly every 2% of the file.
///
/// `ImageRenderer` gives the real `Canvas` output, so the assertions are about whether nearby
/// positions draw differently. Colours are never matched by value — only renders compared with each
/// other — so nothing here breaks when the palette changes.
@MainActor
@Suite("Waveform played/unplayed split")
struct WaveformSplitRenderTests {
    /// 50 bars at the compact 4pt slot, so one bar is 2% of the file.
    private let width: CGFloat = 200
    private let duration: TimeInterval = 120

    /// Flat-topped on purpose: every bar the same height means a difference between two renders can
    /// only come from the colour split, never from the envelope.
    private let envelope = WaveformEnvelope(
        magnitudes: [Float](repeating: 0.8, count: 2_000),
        duration: 120)

    /// What `WaveformView` works out for itself from the width and the style. Repeated here because
    /// the sweeps below have to cover exactly one bar: *less* than one and the old code would have
    /// passed them, more and it would have failed them for the right answer's reason.
    private var barCount: Int {
        let style = WaveformStyle.compact
        return max(1, Int((width + style.barSpacing) / (style.barWidth + style.barSpacing)))
    }

    /// 21 renders spanning one bar, starting from the middle of the file.
    private func sweepAcrossOneBar() throws -> [Data] {
        try warmUp()
        let oneBar = 1.0 / Double(barCount)
        return try (0...20).map { try render(progress: 0.5 + oneBar * Double($0) / 20) }
    }

    /// One render, discarded.
    ///
    /// The *first* rasterisation in a test process is not reliably identical to the ones after it
    /// — whatever `ImageRenderer` and `Canvas` set up on first use, resolving the palette included,
    /// happens inside it. On its own this suite never noticed, because some other test here always
    /// absorbed the warm-up; in the full suite, where ordering varies, the determinism check was
    /// sometimes the first renderer call in the process and its two renders straddled it. That cost
    /// one red run in eight (GitHub #76).
    ///
    /// These tests are about differences *between playhead positions*, so the first frame after
    /// launch is not the subject and discarding it loses nothing.
    private func warmUp() throws {
        _ = try render(progress: 0.5)
    }

    /// Whether two renders differ *meaningfully*.
    ///
    /// Not `!=`. The smallest difference these tests must detect is the clip edge moving one device
    /// pixel, which recolours a whole column: 88 pixels of a 400×88 image, about 0.25% of the
    /// bytes. A threshold an order of magnitude below that catches every real movement while a
    /// handful of stray antialiasing bytes — which byte equality would call a difference — does
    /// not fail the control.
    private func differ(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return true }
        let differing = zip(a, b).reduce(into: 0) { count, pair in
            if pair.0 != pair.1 { count += 1 }
        }
        return Double(differing) / Double(a.count) > 0.0005
    }

    /// Renders grouped by `differ`, so "how many distinct pictures" uses the same tolerance as
    /// "are these two the same". `Set<Data>` would not: it is byte equality by another name.
    private func distinctCount(_ renders: [Data]) -> Int {
        var representatives: [Data] = []
        for render in renders where !representatives.contains(where: { !differ($0, render) }) {
            representatives.append(render)
        }
        return representatives.count
    }

    private func render(progress: Double) throws -> Data {
        // `.compact` draws no playhead line — the colour split *is* the position indicator there
        // (DESIGN.md §3.1), so nothing else in the image can account for a difference.
        let view = WaveformView(
            envelope: envelope,
            progress: progress,
            duration: duration,
            style: .compact,
            isInteractive: false)
            .frame(width: width, height: WaveformStyle.compact.height)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage, "ImageRenderer should rasterise the Canvas")
        // Redrawn into a known pixel format so two renders are comparable byte for byte.
        let context = try #require(CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let byteCount = image.width * image.height * 4
        return try #require(context.data).withMemoryRebound(to: UInt8.self, capacity: byteCount) {
            Data(bytes: $0, count: byteCount)
        }
    }

    /// The control. Without it an always-different comparison — antialiasing jitter, uninitialised
    /// padding, anything nondeterministic — would make the tests below pass for the wrong reason.
    @Test("The same position renders the same picture")
    func renderingIsDeterministic() throws {
        try warmUp()

        #expect(try !differ(render(progress: 0.5), render(progress: 0.5)))
    }

    /// The bug itself, stated as a count.
    ///
    /// Sweeping one bar's width crossed exactly one of the old code's midpoints, so it produced
    /// exactly **two** distinct pictures however finely the sweep was sampled. Clipping to the
    /// playhead instead gives a new one every device pixel or so.
    ///
    /// Counted rather than compared pairwise because a pair of positions can land either side of a
    /// bar without touching it: the first version of this test picked two that both fell in the
    /// *gap* between bars, where there is no ink to recolour and no change is possible.
    @Test("A bar's width of travel gives more than two pictures")
    func splitMovesWithinABar() throws {
        let distinct = distinctCount(try sweepAcrossOneBar())

        #expect(
            distinct > 2,
            "One bar of travel gave \(distinct) distinct renders; two means it still snaps to bars")
    }

    /// And that it keeps changing *across* the sweep rather than changing once. The count above
    /// cannot tell three states in one place from three states in three places; this can.
    @Test("The split keeps moving, it does not snap once")
    func splitIsContinuousAcrossABar() throws {
        let renders = try sweepAcrossOneBar()
        let changes = zip(renders, renders.dropFirst()).filter { differ($0, $1) }.count

        #expect(changes > 2, "\(changes) change(s) across one bar means the split still snaps")
    }

    /// A check on direction, so "different" cannot be satisfied by an arbitrary change: the further
    /// through the file, the more of the waveform is drawn in the played colour, and the start of
    /// the file is played at every position. Needs no colour constant.
    @Test("The played region grows from the left")
    func playedRegionGrowsFromTheLeft() throws {
        try warmUp()
        let quarter = try render(progress: 0.25)
        let threeQuarters = try render(progress: 0.75)

        #expect(differ(quarter, threeQuarters))
        let bytesPerRow = Int(width * 2) * 4
        // The vertical middle, where every bar has ink, and the first eighth of that row, which is
        // played at both positions.
        let row = Int(WaveformStyle.compact.height) * bytesPerRow
        let leftEdge = row..<(row + bytesPerRow / 8)
        #expect(
            !differ(Data(quarter[leftEdge]), Data(threeQuarters[leftEdge])),
            "The start of the file is played at both positions, so it should look the same")
    }
}
