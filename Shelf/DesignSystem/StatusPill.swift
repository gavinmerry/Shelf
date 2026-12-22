import SwiftUI

enum ShelfStatus: String, CaseIterable, Sendable, Hashable, Identifiable {
    case idea = "Idea"
    case inProgress = "In progress"
    case mixing = "Mixing"
    case finished = "Finished"
    case archived = "Archived"

    var id: String { rawValue }

    var title: String { rawValue }

    /// The Library sidebar pluralises the first status only.
    var sidebarTitle: String { self == .idea ? "Ideas" : rawValue }

    var colors: ShelfColorPair {
        switch self {
        case .idea: ShelfColor.statusIdea
        case .inProgress: ShelfColor.statusInProgress
        case .mixing: ShelfColor.statusMixing
        case .finished: ShelfColor.statusFinished
        case .archived: ShelfColor.statusArchived
        }
    }

    /// Statuses are stored as free text, so unknown values are tolerated.
    init?(storedValue: String) {
        let needle = storedValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let match = ShelfStatus.allCases.first(where: { $0.rawValue.lowercased() == needle })
        else { return nil }
        self = match
    }
}

enum ShelfPillSize: Sendable {
    /// 3×9 padding — tables, detail panel, project header.
    case compact
    /// 5×11 padding — the Settings status editor.
    case regular

    var horizontalPadding: CGFloat { self == .compact ? 9 : 11 }
    var verticalPadding: CGFloat { self == .compact ? 3 : 5 }
}

struct StatusPill: View {
    private let title: String
    private let colors: ShelfColorPair
    private let size: ShelfPillSize

    init(_ status: ShelfStatus, size: ShelfPillSize = .compact) {
        self.title = status.title
        self.colors = status.colors
        self.size = size
    }

    /// For user-defined statuses, which have no built-in colour pair.
    init(title: String, colors: ShelfColorPair = ShelfColor.neutral, size: ShelfPillSize = .compact) {
        self.title = title
        self.colors = colors
        self.size = size
    }

    var body: some View {
        Text(title)
            .shelfFont(.smallEmphasis)
            .foregroundStyle(colors.foreground)
            .padding(.horizontal, size.horizontalPadding)
            .padding(.vertical, size.verticalPadding)
            .background(Capsule(style: .continuous).fill(colors.background))
            .fixedSize()
            .accessibilityLabel("Status: \(title)")
    }
}

/// The dashed "+ status" affordance from the Settings mockup.
struct AddStatusPill: View {
    var title: String = "+ status"
    var size: ShelfPillSize = .regular
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .shelfFont(.smallEmphasis)
                .foregroundStyle(ShelfColor.muted)
                .padding(.horizontal, size.horizontalPadding)
                .padding(.vertical, size.verticalPadding)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            ShelfColor.dashedBorder,
                            style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                        )
                )
                .fixedSize()
        }
        .buttonStyle(.plain)
    }
}

#Preview("Status pills") {
    VStack(alignment: .leading, spacing: 16) {
        ShelfSectionLabel("Compact")
        HStack(spacing: 8) {
            ForEach(ShelfStatus.allCases) { StatusPill($0) }
        }
        ShelfSectionLabel("Regular")
        HStack(spacing: 8) {
            ForEach(ShelfStatus.allCases) { StatusPill($0, size: .regular) }
            AddStatusPill {}
        }
        ShelfSectionLabel("Custom")
        HStack(spacing: 8) {
            StatusPill(title: "Stems out", colors: ShelfColor.info)
            StatusPill(title: "On hold")
        }
    }
    .padding(20)
    .shelfTheme()
    .frame(width: 560)
}
