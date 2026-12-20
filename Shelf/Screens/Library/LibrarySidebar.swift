import ShelfCore
import SwiftUI

/// The Library sidebar (DESIGN.md §3.1): statuses, the needs-attention groups, and tags.
///
/// A real `List` rather than styled buttons, so arrow-key navigation and selection come for free.
/// `.badge()` cannot carry the mockup's per-severity count colours, so the counts are drawn in the
/// row instead.
struct LibrarySidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        List(selection: Binding(
            get: { model.libraryFilter },
            set: { if let filter = $0 { model.select(filter) } }
        )) {
            Section {
                row(.allProjects)
                ForEach(model.sidebarStatuses, id: \.self) { status in
                    row(.status(status), title: ShelfStatus(storedValue: status.rawValue)?.sidebarTitle)
                }
            } header: {
                ShelfSectionLabel("Library")
            }

            Section {
                ForEach(NeedsAttention.allCases, id: \.self) { group in
                    row(.needsAttention(group))
                }
            } header: {
                ShelfSectionLabel("Needs attention")
            }

            if !model.tags.isEmpty {
                Section {
                    ForEach(model.tags) { tag in
                        row(.tag(tag.tag))
                    }
                } header: {
                    ShelfSectionLabel("Tags")
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(ShelfColor.sidebar)
        .frame(width: ShelfMetrics.Width.sidebar)
        .accessibilityLabel("Library sections")
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(ShelfColor.border)
                .frame(width: ShelfMetrics.Spacing.hairline)
        }
    }

    @ViewBuilder
    private func row(_ filter: LibraryFilter, title: String? = nil) -> some View {
        let count = model.count(for: filter)

        HStack(spacing: ShelfMetrics.Spacing.m) {
            Text(title ?? filter.title)
                .shelfFont(model.libraryFilter == filter ? .bodyEmphasis : .body)
                .foregroundStyle(model.libraryFilter == filter ? ShelfColor.text : ShelfColor.text2)
                .lineLimit(1)

            Spacer(minLength: ShelfMetrics.Spacing.s)

            if let count {
                Text(ShelfFormat.count(count))
                    .shelfFont(.mono(.small))
                    .foregroundStyle(countColor(filter, count: count))
                    .monospacedDigit()
            }
        }
        .tag(filter)
        .help(filter.isPhaseTwo ? "Backups arrive in Phase 2, so this stays empty for now" : "")
    }

    /// Severity colours only where the mockup uses them; everything benign stays muted.
    private func countColor(_ filter: LibraryFilter, count: Int) -> Color {
        guard count > 0, case let .needsAttention(group) = filter else { return ShelfColor.muted }
        switch group {
        case .missingSamples, .missingPlugins: return ShelfColor.danger.foreground
        case .changedSinceBackup: return ShelfColor.warning.foreground
        case .readyToArchive: return ShelfColor.info.foreground
        }
    }
}
