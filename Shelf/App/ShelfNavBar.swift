import SwiftUI

/// The brand mark from the mockup: a 26×26 accent tile holding four bars.
struct ShelfBrandMark: View {
    var size: CGFloat = 26

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
            .fill(ShelfColor.accent)
            .frame(width: size, height: size)
            .overlay {
                Canvas { context, canvasSize in
                    let unit = canvasSize.width / 24
                    let bars: [(x: CGFloat, top: CGFloat)] = [(4, 6), (9, 10), (14, 4), (19, 12)]
                    var path = Path()
                    for bar in bars {
                        path.move(to: CGPoint(x: bar.x * unit, y: 18 * unit))
                        path.addLine(to: CGPoint(x: bar.x * unit, y: bar.top * unit))
                    }
                    context.stroke(
                        path,
                        with: .color(ShelfColor.onAccent),
                        style: StrokeStyle(lineWidth: 2.4 * unit, lineCap: .round))
                }
                .frame(width: size * 0.62, height: size * 0.62)
            }
            .accessibilityHidden(true)
    }
}

/// Top-level navigation (DESIGN.md §3). A row of pills rather than a segmented control: the
/// mockup's shape, with the keyboard and accessibility behaviour of real buttons.
struct ShelfNavBar: View {
    @Binding var selection: ShelfTab

    var body: some View {
        HStack(spacing: ShelfMetrics.Spacing.xs) {
            ForEach(ShelfTab.allCases) { tab in
                Button(tab.title) { selection = tab }
                    .buttonStyle(ShelfNavItemStyle(isSelected: selection == tab))
                    .accessibilityAddTraits(selection == tab ? [.isSelected] : [])
                    .help(tab.isPhaseTwo ? "\(tab.title) \(ShelfGlyph.emDash) coming in Phase 2" : tab.title)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sections")
    }
}

struct ShelfNavItemStyle: ButtonStyle {
    var isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .shelfFont(isSelected ? .bodyEmphasis : .body)
            .foregroundStyle(isSelected ? ShelfColor.text : ShelfColor.text2)
            .padding(.horizontal, ShelfMetrics.Spacing.l)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: ShelfMetrics.Radius.chip, style: .continuous)
                    .fill(isSelected ? ShelfColor.fill : .clear))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

private struct NavBarPreviewHost: View {
    @State private var tab: ShelfTab = .library

    var body: some View {
        HStack(spacing: ShelfMetrics.Spacing.l) {
            ShelfBrandMark()
            Text("Shelf").shelfFont(.wordmark)
            ShelfNavBar(selection: $tab)
        }
        .padding()
        .shelfTheme()
    }
}

#Preview("Nav bar") {
    NavBarPreviewHost()
}
