import Foundation
import ShelfCore

/// Wording and number formatting for the archive wizard (DESIGN.md §3.6, §6).
///
/// Pure functions over values, the same reason `BackupText` is: every sentence the wizard can show
/// becomes a test instead of a project somebody has to archive by hand to read it.
enum ArchiveText {
    // MARK: - Step 2: collected samples that are not the size the set expected (GitHub #43)

    /// The headline for `ArchiveCollectReport.sizeMismatches`, or `nil` when there are none.
    ///
    /// **Informational, never a blocker.** `OriginalFileSize` describes the file as Live last saw
    /// it, so a sample re-downloaded from Splice — or any file legitimately replaced since the set
    /// was saved — makes a stale value disagree with a perfectly good archive. It is still the only
    /// signal there is for a plan that paired reference A with the copy of sample B, which both of
    /// collect's gates wave through because the reference resolves and the file is really there.
    static func sizeMismatchHeadline(_ mismatches: [ArchiveCollectReport.SizeMismatch]) -> String? {
        guard !mismatches.isEmpty else { return nil }
        let count = ShelfFormat.count(mismatches.count)
        return mismatches.count == 1
            ? "1 collected sample is not the size the set expected"
            : "\(count) collected samples are not the size the set expected"
    }

    static let sizeMismatchExplanation =
        "Usually that means the file was replaced since the set was saved \(ShelfGlyph.emDash) a "
        + "Splice sample downloaded again, say \(ShelfGlyph.emDash) and the archive is fine. Check "
        + "the list if you were not expecting it: it is also what a sample collected under the "
        + "wrong name would look like."

    /// One line per mismatch: the file, then what the set recorded against what was collected.
    ///
    /// Both numbers, because one of them on its own says nothing: a real swap is recognisable only
    /// by the two disagreeing.
    static func sizeMismatchLine(_ mismatch: ArchiveCollectReport.SizeMismatch) -> String {
        // The path comes from the staged set's rewritten `FileRef`, so it is normally
        // `Samples/Collected/<name>`. Empty would mean a reference carrying no `RelativePath` at
        // all; name it by its set and position rather than drawing a blank row.
        let name = mismatch.relativePath.isEmpty
            ? "\(mismatch.set) reference \(mismatch.index)"
            : URL(fileURLWithPath: mismatch.relativePath).lastPathComponent
        return name
            + "\(ShelfGlyph.separator)set \(ShelfFormat.fileSize(mismatch.recorded))"
            + "\(ShelfGlyph.separator)collected \(ShelfFormat.fileSize(mismatch.found))"
    }

    /// How many lines the panel lists before summarising the rest. A real swap shows up in the
    /// first few; a library the user re-downloaded wholesale would otherwise fill the wizard.
    static let sizeMismatchListLimit = 5

    /// "and 3 more", or `nil` when the list showed everything.
    static func sizeMismatchOverflow(_ mismatches: [ArchiveCollectReport.SizeMismatch]) -> String? {
        let extra = mismatches.count - sizeMismatchListLimit
        guard extra > 0 else { return nil }
        return "and \(ShelfFormat.count(extra)) more"
    }
}
