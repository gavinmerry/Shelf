import Foundation
import SwiftUI

/// What the transport controls need to draw, lifted out of `BouncePlayer` so the views are
/// previewable and testable without an audio engine.
struct PlayerTransport: Equatable {
    var isPlaying: Bool = false
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var levels: MeterSnapshot = .silent

    init(
        isPlaying: Bool = false,
        position: TimeInterval = 0,
        duration: TimeInterval = 0,
        levels: MeterSnapshot = .silent
    ) {
        self.isPlaying = isPlaying
        self.position = position
        self.duration = duration
        self.levels = levels
    }

    /// Read this inside a view's `body`, never when building the view in a parent: the properties
    /// are observable and tick ~30 times a second while playing, so the read should scope the
    /// redraw to the player itself.
    @MainActor
    init(player: BouncePlayer) {
        // A drag pauses the audio; the button should still read "Pause" until the drag ends.
        isPlaying = player.isPlaying || player.isScrubbing
        position = player.position
        duration = player.duration
        levels = player.levels
    }

    var progress: Double {
        duration > 0 ? min(1, max(0, position / duration)) : 0
    }

    /// `2:14 / 6:12`.
    var elapsedText: String { ShelfFormat.elapsed(position, of: duration) }

    /// `−3:58`, the time left. The large panel shows this next to `elapsedText`; the bar has no
    /// room for it. An em dash until a duration is known, never `−0:00`.
    var remainingText: String {
        guard duration > 0 else { return ShelfGlyph.empty }
        return "\(ShelfGlyph.minus)\(ShelfFormat.duration(max(0, duration - position)))"
    }
}

extension BouncePlayer {
    /// Bridges `WaveformView`'s scrub callback to the player's begin/scrub/end protocol, including
    /// the accessibility case where only `.ended` arrives.
    func applyScrub(_ phase: WaveformScrubPhase, fraction: Double) {
        guard duration > 0 else { return }
        let seconds = min(max(0, fraction), 1) * duration
        switch phase {
        case .began:
            beginScrubbing()
            scrub(to: seconds)
        case .changed:
            scrub(to: seconds)
        case .ended:
            if isScrubbing {
                scrub(to: seconds)
                endScrubbing()
            } else {
                seek(to: seconds)
            }
        }
    }
}

/// Values that can be missing or non-finite: silence measures as `-infinity`, and a bounce that
/// has not been analysed yet has nothing to show. Both render as an em dash, never as a zero.
enum PlayerReadoutFormat {
    static func lufs(_ value: Double?) -> String {
        finite(value).map(ShelfFormat.lufs) ?? ShelfGlyph.empty
    }

    static func truePeak(_ value: Double?) -> String {
        finite(value).map(ShelfFormat.truePeak) ?? ShelfGlyph.empty
    }

    static func loudnessRange(_ value: Double?) -> String {
        finite(value).map(ShelfFormat.loudnessRange) ?? ShelfGlyph.empty
    }

    static func correlation(_ value: Double?) -> String {
        finite(value).map(ShelfFormat.correlation) ?? ShelfGlyph.empty
    }

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }
}
