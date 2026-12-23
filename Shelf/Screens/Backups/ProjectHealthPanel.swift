import ShelfCore
import SwiftUI

/// The **Project health** column (DESIGN.md §3.3).
///
/// Quiet by default (principle 7): a card with nothing to report is left out rather than shown
/// as a zero, and only missing samples and missing plugins are red. Duplicate samples is amber
/// and explicitly informational — copying a sample into two projects is a normal thing to do.
struct ProjectHealthPanel: View {
    let report: ProjectHealthReport
    let onOpenProject: (Int64) -> Void

    var body: some View {
        ShelfPanel("Project health") {
            let cards = report.cards.filter { !$0.isEmpty }
            if cards.isEmpty {
                Text("Nothing needs attention.")
                    .shelfFont(.body)
                    .foregroundStyle(ShelfColor.muted)
            } else {
                ForEach(cards) { card in
                    ProjectHealthCardView(card: card, onOpenProject: onOpenProject)
                }
            }
        }
    }
}

struct ProjectHealthCardView: View {
    let card: ProjectHealthCard
    let onOpenProject: (Int64) -> Void

    var body: some View {
        ShelfCard(.inset, spacing: ShelfMetrics.Spacing.s) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.title)
                    .shelfFont(.bodyEmphasis)
                    .foregroundStyle(tone)
                Spacer(minLength: ShelfMetrics.Spacing.m)
                if let count = countText {
                    Text(count)
                        .shelfFont(.mono(.small))
                        .foregroundStyle(ShelfColor.muted)
                }
            }

            Text(card.detail)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.text2)
                .fixedSize(horizontal: false, vertical: true)

            if let first = card.projects.first {
                Button(card.actionLabel) { onOpenProject(first.id) }
                    .buttonStyle(.link)
                    .shelfFont(.small)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(card.title). \(card.detail)")
    }

    /// Byte counts are formatted here, not in `ShelfCore`: that target must build on Linux and
    /// the only byte formatter available to it is locale-dependent.
    private var countText: String? {
        if let bytes = card.byteCount {
            return ShelfFormat.fileSize(bytes)
        }
        return card.countText
    }

    private var tone: Color {
        switch card.tone {
        case .danger: ShelfColor.danger.foreground
        case .warning: ShelfColor.warning.foreground
        case .info: ShelfColor.info.foreground
        case .neutral: ShelfColor.text
        }
    }
}
