import SwiftUI

enum ShelfBannerKind: Sendable, CaseIterable {
    /// Missing samples / missing plugins. The only loud state (principle 7).
    case danger
    /// The Settings tip box: amber fill, no border, no icon by default.
    case warning
    /// "Archived on 19 Nov · not on this Mac".
    case info

    var colors: ShelfBannerColors {
        switch self {
        case .danger: ShelfColor.dangerBanner
        case .warning: ShelfColor.warningBanner
        case .info: ShelfColor.infoBanner
        }
    }

    var symbol: String {
        switch self {
        case .danger: "exclamationmark.triangle.fill"
        case .warning: "lightbulb.fill"
        case .info: "archivebox.fill"
        }
    }

    var showsBorder: Bool { self != .warning }
}

/// An in-window banner, not an alert. `actions` sits on the trailing edge and
/// should hold `.shelfDanger` / `.shelfDangerGhost` buttons for `.danger`.
struct ShelfBanner<Actions: View>: View {
    private let kind: ShelfBannerKind
    private let title: String?
    private let message: String
    private let showsIcon: Bool
    private let onDismiss: (() -> Void)?
    private let actions: () -> Actions

    init(
        _ kind: ShelfBannerKind,
        title: String? = nil,
        message: String,
        showsIcon: Bool = true,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder actions: @escaping () -> Actions
    ) {
        self.kind = kind
        self.title = title
        self.message = message
        self.showsIcon = showsIcon
        self.onDismiss = onDismiss
        self.actions = actions
    }

    var body: some View {
        let colors = kind.colors
        HStack(alignment: .center, spacing: ShelfMetrics.Spacing.l) {
            if showsIcon {
                Image(systemName: kind.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(colors.icon)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                if let title {
                    Text(title)
                        .shelfFont(.bodyStrong)
                        .foregroundStyle(colors.title)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(message)
                    .shelfFont(.small)
                    .foregroundStyle(colors.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            actions()

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(colors.body)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss until next scan")
            }
        }
        .padding(.horizontal, ShelfMetrics.Padding.card)
        .padding(.vertical, ShelfMetrics.Spacing.l)
        .background(
            RoundedRectangle(cornerRadius: ShelfMetrics.Radius.card, style: .continuous)
                .fill(colors.background)
        )
        .overlay {
            if kind.showsBorder {
                RoundedRectangle(cornerRadius: ShelfMetrics.Radius.card, style: .continuous)
                    .strokeBorder(colors.border, lineWidth: 1)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

extension ShelfBanner where Actions == EmptyView {
    init(
        _ kind: ShelfBannerKind,
        title: String? = nil,
        message: String,
        showsIcon: Bool = true,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(
            kind,
            title: title,
            message: message,
            showsIcon: showsIcon,
            onDismiss: onDismiss,
            actions: { EmptyView() }
        )
    }
}

#Preview("Banners") {
    VStack(spacing: 14) {
        ShelfBanner(
            .danger,
            title: "3 samples are missing in \u{201C}untitled jam 14 Oct\u{201D}",
            message: "vox chop 2.wav and 2 others can\u{2019}t be found. Live will open the set with those clips silent. Open it in Live to locate them.",
            onDismiss: {}
        ) {
            Button("Open in Live") {}.buttonStyle(.shelfDanger)
            Button("See which clips") {}.buttonStyle(.shelfDangerGhost)
        }

        ShelfBanner(
            .warning,
            message: "Tip: if a cloud storage app keeps some of these files online-only, Live may have to download them when a set opens. Shelf will warn you if it spots online-only files.",
            showsIcon: false
        )

        ShelfBanner(
            .info,
            title: "Archived on 19 Nov \(ShelfGlyph.middot) not on this Mac",
            message: "The project lives in a verified zip on your NAS and in your cloud folder. You can still listen to it and see everything about it here."
        ) {
            Button("Restore to this Mac") {}.buttonStyle(.shelfActionSecondary)
        }
    }
    .padding(20)
    .shelfTheme()
    .frame(width: 760)
}
