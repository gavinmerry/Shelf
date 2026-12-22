import ShelfCore
import SwiftUI

/// The missing-samples banner (DESIGN.md §3.1) — the loudest thing in the app, and the one
/// warning the whole Library screen exists to deliver. It names the project, gives a count and
/// one example file, and says plainly what Live will do.
///
/// Wording follows the mockup. It is dismissible until the next scan.
struct MissingSamplesBanner: View {
    @Environment(AppModel.self) private var model

    let row: LibraryRow
    let onDismiss: () -> Void

    @State private var exampleFileName: String?

    var body: some View {
        ShelfBanner(
            .danger,
            title: title,
            message: message,
            onDismiss: onDismiss
        ) {
            Button("Open in Live") { LibraryActions.openInLive(row) }
                .buttonStyle(.shelf(.primary, height: ShelfMetrics.Height.smallButton))
                .disabled(row.currentSetURL == nil)

            Button("See which clips") { model.openProject(id: row.id) }
                .buttonStyle(.shelf(.secondary, height: ShelfMetrics.Height.smallButton))
        }
        .task(id: row.id) {
            let missing = try? await model.database.library.missingSamples(projectID: row.id)
            exampleFileName = missing?.lazy
                .compactMap { $0.path ?? $0.relativePath }
                .first { !$0.isEmpty }
                .map { URL(fileURLWithPath: $0).lastPathComponent }
        }
    }

    private var title: String {
        let count = row.missingSampleCount
        let noun = count == 1 ? "sample is" : "samples are"
        return "\(count) \(noun) missing in \(ShelfGlyph.leftQuote)\(row.name)\(ShelfGlyph.rightQuote)"
    }

    private var message: String {
        let others = row.missingSampleCount - 1
        let lead: String
        if let exampleFileName {
            lead = others > 0
                ? "\(exampleFileName) and \(others) \(others == 1 ? "other" : "others") can\(ShelfGlyph.apostrophe)t be found."
                : "\(exampleFileName) can\(ShelfGlyph.apostrophe)t be found."
        } else {
            lead = "Some referenced samples can\(ShelfGlyph.apostrophe)t be found."
        }
        return "\(lead) Live will open the set with those clips silent. Open it in Live to locate them."
    }
}
