import SwiftUI

/// The Settings groups DESIGN.md §3.5 lists, minus **Connected accounts**: SoundCloud is
/// Phase 3 and has nothing behind it, so the group is absent rather than shown empty.
enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case libraryFolders
    case bouncesAndAudio
    case statusesAndTags
    case abletonLive
    case dataAndPrivacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .libraryFolders: "Library folders"
        case .bouncesAndAudio: "Bounces & audio"
        case .statusesAndTags: "Statuses & tags"
        case .abletonLive: "Ableton Live"
        case .dataAndPrivacy: "Data & privacy"
        }
    }

    var symbol: String {
        switch self {
        case .libraryFolders: "folder"
        case .bouncesAndAudio: "waveform"
        case .statusesAndTags: "tag"
        case .abletonLive: "music.note.house"
        case .dataAndPrivacy: "lock.shield"
        }
    }
}

/// The left-hand group list. The mockup uses in-page anchors over one long column; a real
/// macOS Settings window switches panes, so this does too.
struct SettingsNavList: View {
    @Binding var selection: SettingsSection?

    var body: some View {
        List(selection: $selection) {
            ForEach(SettingsSection.allCases) { section in
                Label(section.title, systemImage: section.symbol)
                    .shelfFont(.body)
                    .tag(section)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(ShelfColor.sidebar)
        .frame(width: 208)
        .accessibilityLabel("Settings groups")
    }
}

#Preview("Settings nav") {
    SettingsNavPreview()
        .shelfTheme()
        .frame(width: 260, height: 300)
}

private struct SettingsNavPreview: View {
    @State private var selection: SettingsSection? = .libraryFolders

    var body: some View {
        SettingsNavList(selection: $selection)
    }
}
