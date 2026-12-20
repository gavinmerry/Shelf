import AVFoundation
import Foundation
import ShelfCore

enum AudioDecodeError: Error, LocalizedError, Equatable {
    case unreadable(path: String, reason: String)
    case emptyFile(path: String)
    case bufferAllocationFailed(path: String)

    var errorDescription: String? {
        switch self {
        case let .unreadable(path, reason):
            "Couldn't read \(URL(fileURLWithPath: path).lastPathComponent): \(reason)"
        case let .emptyFile(path):
            "\(URL(fileURLWithPath: path).lastPathComponent) contains no audio."
        case let .bufferAllocationFailed(path):
            "Couldn't allocate a decode buffer for \(URL(fileURLWithPath: path).lastPathComponent)."
        }
    }
}

struct AudioFileProperties: Sendable, Hashable {
    var sampleRate: Double
    var channelCount: Int
    var frameCount: Int

    var format: AudioFormat {
        AudioFormat(sampleRate: sampleRate, channelCount: channelCount)
    }

    var duration: TimeInterval {
        sampleRate > 0 ? Double(frameCount) / sampleRate : 0
    }
}

/// Decodes bounces to deinterleaved Float32 at the file's own sample rate and pushes them in
/// blocks. This is the only place in Shelf that opens an audio file; `ShelfCore` does the maths.
enum AudioFileDecoder {
    /// DESIGN.md §4.9.
    static let bounceExtensions: Set<String> = ["wav", "aif", "aiff", "flac", "mp3", "m4a"]

    static let defaultBlockFrames: AVAudioFrameCount = 65_536

    /// `eofErr`. Reading past `AVAudioFile.length` throws this instead of returning zero frames.
    private static let endOfFileStatus = -39

    static func isBounceExtension(_ url: URL) -> Bool {
        bounceExtensions.contains(url.pathExtension.lowercased())
    }

    static func open(_ url: URL) throws -> AVAudioFile {
        do {
            return try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            throw AudioDecodeError.unreadable(path: url.path, reason: error.localizedDescription)
        }
    }

    /// Header-only: what the file declares, without decoding it.
    static func properties(of url: URL) throws -> AudioFileProperties {
        let file = try open(url)
        return declaredProperties(of: file)
    }

    static func declaredProperties(of file: AVAudioFile) -> AudioFileProperties {
        let format = file.processingFormat
        return AudioFileProperties(
            sampleRate: format.sampleRate,
            channelCount: Int(format.channelCount),
            frameCount: Int(file.length)
        )
    }

    /// Streams `url` through `onBlock` in `blockFrames`-sized blocks, reusing one buffer, so memory
    /// stays flat regardless of file length. `onOpen` sees the properties the file *declares*; the
    /// return value carries the frame count actually decoded, which is lower when a compressed
    /// file's declared length is an estimate.
    ///
    /// Throws `CancellationError` if the surrounding task is cancelled between blocks.
    @discardableResult
    static func decode(
        _ url: URL,
        blockFrames: AVAudioFrameCount = defaultBlockFrames,
        onOpen: (AudioFileProperties) throws -> Void = { _ in },
        onBlock: (_ channels: [UnsafeBufferPointer<Float>], _ frameCount: Int) throws -> Void
    ) throws -> AudioFileProperties {
        let file = try open(url)
        let declared = declaredProperties(of: file)
        guard declared.frameCount > 0, declared.channelCount > 0 else {
            throw AudioDecodeError.emptyFile(path: url.path)
        }
        try onOpen(declared)

        guard
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: blockFrames),
            let data = buffer.floatChannelData
        else {
            throw AudioDecodeError.bufferAllocationFailed(path: url.path)
        }

        // An AVAudioPCMBuffer's channel pointers are stable for its lifetime, so these views are
        // built once and the per-block call allocates nothing. `frameCount` tells the consumer how
        // much of each view is live.
        let channels = (0..<declared.channelCount).map {
            UnsafeBufferPointer(start: data[$0], count: Int(blockFrames))
        }

        var decodedFrames = 0
        while file.framePosition < file.length {
            if Task.isCancelled { throw CancellationError() }
            do {
                try file.read(into: buffer)
            } catch let error as NSError where error.code == endOfFileStatus {
                break
            } catch {
                throw AudioDecodeError.unreadable(path: url.path, reason: error.localizedDescription)
            }
            let frames = Int(buffer.frameLength)
            guard frames > 0 else { break }
            try onBlock(channels, frames)
            decodedFrames += frames
        }

        var decoded = declared
        decoded.frameCount = decodedFrames
        return decoded
    }
}
