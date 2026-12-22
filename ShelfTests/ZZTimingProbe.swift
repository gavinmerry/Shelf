import Foundation
import Testing
@testable import Shelf

@Suite("Timing probe")
struct ZZTimingProbe {
    @Test("time the real bounce", .timeLimit(.minutes(5)))
    func timeRealBounce() throws {
        let path = "/Users/gavinmerry/Music/Ableton/My Projects/dub_techo_roller Project/dub_techo_roller.mp3"
        try #require(FileManager.default.fileExists(atPath: path))
        let url = URL(fileURLWithPath: path)
        let start = Date()
        let analysis = try BounceAnalyzer.analyze(url, peakBuckets: 2_000)
        let elapsed = Date().timeIntervalSince(start)
        let dur = analysis.properties.duration
        print("TIMING duration=\(String(format: "%.1f", dur))s analysis=\(String(format: "%.2f", elapsed))s ratio=\(String(format: "%.0f", dur/elapsed))x realtime")
    }
}
