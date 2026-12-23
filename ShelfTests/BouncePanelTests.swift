import Foundation
import ShelfCore
import Testing
@testable import Shelf

/// The pieces the project page's Bounces panel is assembled from (DESIGN.md §3.2): which bounce
/// the page has selected, the order the tabs come in, and the time readout under the waveform.
///
/// None of this needs an audio engine or a view — that is the point of keeping it out of
/// `BouncePlayerPanel`.

@Suite("The project page's bounce selection")
struct BounceSelectionTests {
    private let mixV4 = URL(fileURLWithPath: "/tmp/Night Bus Home/mix v4.wav")
    private let mixV3 = URL(fileURLWithPath: "/tmp/Night Bus Home/mix v3.wav")

    @Test("Nothing is selected until something is")
    func startsEmpty() {
        let selection = BounceSelection()
        #expect(selection.selection(for: 1) == nil)
    }

    @Test("A choice survives being read again, which is what a redraw does")
    func remembersTheChoice() {
        var selection = BounceSelection()
        selection.select(mixV3, for: 1)
        #expect(selection.selection(for: 1) == mixV3)
        #expect(selection.selection(for: 1) == mixV3)
    }

    /// The reason this type exists. A bare `URL?` would hand project 2 project 1's bounce until
    /// the panel's `onChange(of: items)` fallback caught up, a frame later.
    @Test("Opening another project starts with nothing selected")
    func doesNotLeakAcrossProjects() {
        var selection = BounceSelection()
        selection.select(mixV3, for: 1)
        #expect(selection.selection(for: 2) == nil)
    }

    @Test("Choosing in the second project does not disturb the first")
    func eachProjectKeepsItsOwnLatestChoice() {
        var selection = BounceSelection()
        selection.select(mixV3, for: 1)
        selection.select(mixV4, for: 2)
        #expect(selection.selection(for: 2) == mixV4)
        // Only one project's choice is remembered at a time: coming back to project 1 falls to
        // its newest bounce, which is the state the page opens in anyway.
        #expect(selection.selection(for: 1) == nil)
    }

    @Test("Clearing a selection clears it for that project only")
    func clearing() {
        var selection = BounceSelection()
        selection.select(mixV4, for: 1)
        selection.select(nil, for: 1)
        #expect(selection.selection(for: 1) == nil)
    }
}

@Suite("Bounce tabs")
struct BouncePanelItemTests {
    private func record(_ name: String, mtime: Double) -> BounceRecord {
        BounceRecord(projectID: 1, path: "/tmp/Night Bus Home/\(name)", size: 1, mtime: mtime)
    }

    /// The panel defaults its selection to `items.first`, so "newest first" is what makes the
    /// project page open on the latest export.
    @Test("Newest first, whatever order the database handed them over in")
    func newestFirst() {
        let items = BouncePanelItem.items(from: [
            record("rough v1.wav", mtime: 1_000),
            record("mix v4.wav", mtime: 3_000),
            record("mix v3.wav", mtime: 2_000),
        ])
        #expect(items.map(\.title) == ["mix v4", "mix v3", "rough v1"])
    }

    /// Two files exported in the same second would otherwise swap places between redraws, and
    /// the selection would follow them.
    @Test("Bounces written in the same second keep a stable order")
    func tiesBreakOnPath() {
        let items = BouncePanelItem.items(from: [
            record("b.wav", mtime: 3_000),
            record("a.wav", mtime: 3_000),
        ])
        #expect(items.map(\.title) == ["b", "a"])
    }

    @Test("A tab reads title then day")
    func label() {
        let now = Date(timeIntervalSince1970: 3_000)
        let items = BouncePanelItem.items(from: [record("mix v4.wav", mtime: 3_000)], now: now)
        #expect(items.first?.label == "mix v4 \(ShelfGlyph.middot) today")
    }
}

@Suite("The transport readout")
struct PlayerTransportReadoutTests {
    @Test("Elapsed of total, and the time left")
    func elapsedAndRemaining() {
        let transport = PlayerTransport(position: 134, duration: 372)
        #expect(transport.elapsedText == "2:14 / 6:12")
        #expect(transport.remainingText == "\(ShelfGlyph.minus)3:58")
    }

    /// Nothing loaded yet: a duration of zero is unknown, not "no time left".
    @Test("An unknown duration reads as an em dash, never as a zero")
    func unknownDuration() {
        #expect(PlayerTransport().remainingText == ShelfGlyph.empty)
    }

    /// `position` can land a hair past `duration` when the engine reports the final frame.
    @Test("Playing out reads as nothing left, never as a negative time")
    func neverNegative() {
        let transport = PlayerTransport(position: 372.4, duration: 372)
        #expect(transport.remainingText == "\(ShelfGlyph.minus)0:00")
    }
}
