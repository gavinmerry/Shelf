import Foundation
import ShelfCore

/// One row of the Library sidebar (DESIGN.md §3.1). The selection lives on `AppModel` because
/// the table, the header counts and the detail panel all read from it.
enum LibraryFilter: Hashable, Identifiable, Sendable {
    case allProjects
    case status(ProjectStatus)
    case needsAttention(NeedsAttention)
    case tag(String)

    var id: String {
        switch self {
        case .allProjects: "all"
        case let .status(status): "status.\(status.rawValue)"
        case let .needsAttention(group): "attention.\(group.rawValue)"
        case let .tag(tag): "tag.\(tag)"
        }
    }

    var title: String {
        switch self {
        case .allProjects: "All projects"
        case let .status(status): status.displayName
        case let .needsAttention(group): group.title
        case let .tag(tag): "#\(tag)"
        }
    }

    /// What the Library screen puts above the table when this filter is selected.
    var screenTitle: String {
        switch self {
        case .allProjects: "All projects"
        case let .status(status): status.displayName
        case let .needsAttention(group): group.title
        case let .tag(tag): "#\(tag)"
        }
    }

    var isPhaseTwo: Bool {
        if case let .needsAttention(group) = self { return group.isPhaseTwo }
        return false
    }
}

/// The "Needs attention" sidebar group (DESIGN.md §3.1).
enum NeedsAttention: String, CaseIterable, Hashable, Sendable {
    case missingSamples
    case missingPlugins
    case changedSinceBackup
    case readyToArchive

    var title: String {
        switch self {
        case .missingSamples: "Missing samples"
        case .missingPlugins: "Missing plugins"
        case .changedSinceBackup: "Changed since backup"
        case .readyToArchive: "Ready to archive"
        }
    }

    /// Backups do not exist until Phase 2, so this group has no truthful answer yet and its
    /// count must be shown as unknown rather than as zero.
    var isPhaseTwo: Bool { self == .changedSinceBackup }

    var severity: ShelfSeverity {
        switch self {
        case .missingSamples, .missingPlugins: .danger
        case .changedSinceBackup: .warning
        case .readyToArchive: .info
        }
    }
}
