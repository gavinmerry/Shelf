import Foundation

/// What the project page says about the bounce *as a file* (GitHub #9).
///
/// The panel knew nothing about the file beyond a tooltip on its tab, which meant the one screen
/// where a mix gets judged could not answer "is this the 48k master or the 44.1k rough" or "which
/// of these is the one I sent". These are the facts that settle that, and `ShelfFormat` turns them
/// into the line under the waveform.
///
/// A struct of plain values rather than a view model: nothing here touches the player, so it is the
/// same whether the bounce is loaded, parked or only analysed.
struct BounceFileFacts: Equatable, Sendable {
    /// `WAV`, `AIFF`, `FLAC` — the extension, uppercased, which is what a producer calls it.
    var fileType: String
    var sampleRate: Double?
    var channelCount: Int?
    /// Nil when the file has gone since it was indexed, which is a thing that happens: bounces get
    /// moved out of the project folder.
    var sizeBytes: Int64?

    /// `WAV · 48 kHz · Stereo · 42.1 MB`, dropping anything not known rather than showing a gap.
    var summary: String {
        var parts = [fileType]
        if let sampleRate, sampleRate > 0 { parts.append(BounceFileFacts.sampleRateText(sampleRate)) }
        if let channelCount, channelCount > 0 {
            parts.append(BounceFileFacts.channelText(channelCount))
        }
        if let sizeBytes, sizeBytes > 0 { parts.append(ShelfFormat.fileSize(sizeBytes)) }
        return parts.joined(separator: ShelfGlyph.separator)
    }

    /// `44.1 kHz`, `48 kHz`, `96 kHz` — a decimal only when there is one, because "48.0 kHz" reads
    /// like a measurement rather than a setting.
    static func sampleRateText(_ hertz: Double) -> String {
        let kilohertz = hertz / 1_000
        let rounded = (kilohertz * 10).rounded() / 10
        return rounded == rounded.rounded()
            ? "\(Int(rounded)) kHz"
            : "\(ShelfFormat.decimal(rounded, places: 1)) kHz"
    }

    /// Named layouts for the ones that have names, and a count for anything else — a six-channel
    /// bounce out of Live is not something to call "5.1" without knowing the order.
    static func channelText(_ count: Int) -> String {
        switch count {
        case 1: "Mono"
        case 2: "Stereo"
        default: "\(count) channels"
        }
    }

    /// Reads the size from disk, which is the only one of these the analysis does not already
    /// know. Returns nil rather than zero when the file has gone.
    static func forFile(
        at url: URL,
        sampleRate: Double? = nil,
        channelCount: Int? = nil
    ) -> BounceFileFacts {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
        return BounceFileFacts(
            fileType: url.pathExtension.uppercased(),
            sampleRate: sampleRate,
            channelCount: channelCount,
            sizeBytes: size)
    }
}
