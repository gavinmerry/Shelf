import Foundation

/// Top-level navigation (DESIGN.md §3). Settings is one of these rather than a separate
/// window scene; see `ShelfCommands` for how ⌘, reaches it.
enum ShelfTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case library
    case backupsAndHealth
    case plugins
    case archive
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .library: "Library"
        case .backupsAndHealth: "Backups & health"
        case .plugins: "Plugins"
        case .archive: "Archive"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .library: "square.stack.3d.up"
        case .backupsAndHealth: "externaldrive.badge.timemachine"
        case .plugins: "puzzlepiece.extension"
        case .archive: "archivebox"
        case .settings: "gearshape"
        }
    }

    /// Backups and Archive are DESIGN.md §10 Phase 2. They are shown, and say so.
    var isPhaseTwo: Bool {
        switch self {
        case .backupsAndHealth, .archive: true
        case .library, .plugins, .settings: false
        }
    }

    /// ⌘1 … ⌘5.
    var keyboardShortcut: Character {
        switch self {
        case .library: "1"
        case .backupsAndHealth: "2"
        case .plugins: "3"
        case .archive: "4"
        case .settings: "5"
        }
    }
}
