import SwiftUI

/// The mockup has no empty states; this is the house style for them.
struct EmptyStateView: View {
    private let symbol: String
    private let title: String
    private let message: String?
    private let actionTitle: String?
    private let action: (() -> Void)?

    init(
        symbol: String,
        title: String,
        message: String? = nil,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(ShelfColor.disabled)
                .accessibilityHidden(true)

            Text(title)
                .shelfFont(.sectionHeading)
                .foregroundStyle(ShelfColor.text2)
                .multilineTextAlignment(.center)

            if let message {
                Text(message)
                    .shelfFont(.small)
                    .foregroundStyle(ShelfColor.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 340)
            }

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.shelfSecondary)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
        .accessibilityElement(children: .contain)
    }
}

#Preview("Empty states") {
    VStack(spacing: 0) {
        EmptyStateView(
            symbol: "square.stack.3d.up.slash",
            title: "No projects yet",
            message: "Add a folder that holds your Live sets and Shelf will read them. It only reads \(ShelfGlyph.emDash) nothing moves unless you ask.",
            actionTitle: "Add folder\(ShelfGlyph.ellipsis)"
        ) {}
        ShelfDivider()
        EmptyStateView(
            symbol: "magnifyingglass",
            title: "No matches",
            message: "Nothing matches \u{201C}vox chop\u{201D} in projects, plugins, samples or notes."
        )
        ShelfDivider()
        EmptyStateView(symbol: "waveform.slash", title: "No bounce yet")
    }
    .shelfTheme()
    .frame(width: 560, height: 680)
}
