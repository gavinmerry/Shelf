import Foundation
import Testing

import ShelfCore

@Suite("ALS parser throughput")
struct ALSParserPerformanceTests {
    /// A real library is ~593 sets, so the per-set cost is the number that matters.
    @Test("One pass over the 1.9 MB fixture set stays well under a second")
    func singleSetThroughput() throws {
        let compressed = try Data(contentsOf: ALSFixtures.currentSet)
        let xml = try ALSGunzip.decompress(compressed)

        var best = Double.greatestFiniteMagnitude
        var total = 0.0
        let runs = 5
        for _ in 0..<runs {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = try ALSParser.parse(fileContents: compressed)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            best = min(best, elapsed)
            total += elapsed
        }

        print(
            """
            ALS parse timing — \(ALSFixtures.currentSet.lastPathComponent)
              compressed: \(compressed.count) bytes, inflated: \(xml.count) bytes
              best of \(runs): \(String(format: "%.1f", best)) ms
              mean:          \(String(format: "%.1f", total / Double(runs))) ms
              projected 593 sets, single thread: \
            \(String(format: "%.1f", best * 593 / 1000)) s
            """
        )

        #expect(best < 1000)
    }

    @Test("Parsing every fixture set in one go")
    func wholeFixtureProject() throws {
        let start = DispatchTime.now().uptimeNanoseconds
        var bytes = 0
        for url in ALSFixtures.allSetsOldestFirst {
            let data = try Data(contentsOf: url)
            bytes += data.count
            _ = try ALSParser.parse(fileContents: data)
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        print(
            "ALS parse timing — 5 sets (\(bytes) compressed bytes) in "
                + String(format: "%.1f", elapsed) + " ms"
        )
        #expect(elapsed < 5000)
    }
}
