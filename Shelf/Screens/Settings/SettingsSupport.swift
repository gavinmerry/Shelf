import Foundation
import SwiftUI

/// 12pt muted helper text under a control.
struct SettingsCaption: View {
    private let content: Text

    init(_ text: String) {
        self.content = Text(text).shelfFont(.small)
    }

    init(_ text: Text) {
        self.content = text
    }

    var body: some View {
        content
            .foregroundStyle(ShelfColor.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Says in the window, not only in a tooltip, that a control is switched off because the
/// feature behind it is not built. Honest beats finished-looking (DESIGN.md §10).
struct SettingsNotYetNote: View {
    let text: String

    var body: some View {
        Label {
            Text(text).shelfFont(.small)
        } icon: {
            Image(systemName: "clock.badge.questionmark")
                .font(.system(size: 11))
        }
        .foregroundStyle(ShelfColor.disabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum SettingsPath {
    /// `~/Music/Ableton/Projects` rather than `/Users/you/Music/…`, as the mockup shows.
    static func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

#Preview("Settings support") {
    VStack(alignment: .leading, spacing: 12) {
        SettingsCaption("Shelf only reads these folders; nothing moves unless you ask.")
        SettingsNotYetNote(text: "A/B comparison arrives in Phase 3, so there is nothing to match yet.")
        Text(SettingsPath.abbreviated(NSHomeDirectory() + "/Music/Ableton/Projects"))
            .shelfNumeric(.body)
    }
    .padding(20)
    .shelfTheme()
    .frame(width: 520)
}
