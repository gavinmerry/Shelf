import Foundation
import ShelfCore
import Testing
@testable import Shelf

/// The wizard's step 2 list of collected samples that are not the size the set expected
/// (GitHub #43).
@Suite("Archive wizard wording")
struct ArchiveTextTests {
    private func mismatch(
        _ relativePath: String,
        recorded: Int64 = 1_000_000,
        found: Int64 = 2_000_000
    ) -> ArchiveCollectReport.SizeMismatch {
        ArchiveCollectReport.SizeMismatch(
            set: "Night Bus Home.als",
            index: 3,
            relativePath: relativePath,
            recorded: recorded,
            found: found)
    }

    /// The normal case is the quiet one (principle 7): nothing to say, so nothing is drawn.
    @Test func noMismatchesSaysNothing() {
        #expect(ArchiveText.sizeMismatchHeadline([]) == nil)
        #expect(ArchiveText.sizeMismatchOverflow([]) == nil)
    }

    @Test func theHeadlineCountsTheMismatches() {
        #expect(ArchiveText.sizeMismatchHeadline([mismatch("Samples/Collected/kick.wav")])
            == "1 collected sample is not the size the set expected")
        #expect(ArchiveText.sizeMismatchHeadline((1...3).map { mismatch("Samples/Collected/\($0).wav") })
            == "3 collected samples are not the size the set expected")
    }

    /// It must read as information, not as a failure: a stale `OriginalFileSize` is the likely
    /// cause and the archive is fine.
    @Test func theExplanationSaysItIsProbablyNotAFault() {
        let text = ArchiveText.sizeMismatchExplanation
        #expect(text.contains("replaced since the set was saved"))
        #expect(text.contains("the archive is fine"))
        #expect(!text.lowercased().contains("error"))
        #expect(!text.lowercased().contains("failed"))
    }

    /// Both numbers, so a real swap is recognisable: the set says one size, the collected file is
    /// another.
    @Test func eachLineNamesTheFileAndBothSizes() {
        let line = ArchiveText.sizeMismatchLine(
            mismatch("Samples/Collected/kick.wav", recorded: 1_000_000, found: 2_000_000))
        #expect(line.hasPrefix("kick.wav"))
        #expect(line.contains("set \(ShelfFormat.fileSize(1_000_000))"))
        #expect(line.contains("collected \(ShelfFormat.fileSize(2_000_000))"))
        #expect(!line.contains("Samples/Collected"), "the folder is the same for all of them")
    }

    /// A reference with no relative path at all names its set and position rather than drawing a
    /// row that begins with a separator and no file.
    @Test func aReferenceWithNoPathStillNamesItself() {
        let line = ArchiveText.sizeMismatchLine(mismatch(""))
        #expect(line.hasPrefix("Night Bus Home.als reference 3"))
    }

    /// A library the user re-downloaded wholesale would otherwise fill the wizard with rows; the
    /// first few are what a real swap shows up in.
    @Test func aLongListIsCutOffAndCounted() {
        let many = (1...9).map { mismatch("Samples/Collected/\($0).wav") }
        #expect(ArchiveText.sizeMismatchOverflow(many) == "and 4 more")
        #expect(ArchiveText.sizeMismatchListLimit == 5)
        #expect(ArchiveText.sizeMismatchOverflow(Array(many.prefix(5))) == nil)
    }
}
