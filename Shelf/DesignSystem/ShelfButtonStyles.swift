import SwiftUI

enum ShelfButtonRole: Sendable {
    /// Accent fill, `#111215` label, 13/600.
    case primary
    /// `#1E2025` with a `#2C2F36` border, 13/500.
    case secondary
    /// `#16171B` with a `#2C2F36` border, 12pt — the small inline buttons.
    case quiet
    /// `#FF8A65` fill with a `#111215` label — the banner's main action.
    case danger
    /// Transparent with a `#6B3426` border and `#FFB199` label.
    case dangerGhost
}

struct ShelfButtonStyle: ButtonStyle {
    var role: ShelfButtonRole = .secondary
    var height: CGFloat = ShelfMetrics.Height.control
    var isFullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(style: self, configuration: configuration)
    }

    /// A nested view so the style can read `isEnabled`: a disabled control must look disabled,
    /// and several Phase 1 buttons are deliberately disabled pending Phase 2.
    private struct StyledLabel: View {
        let style: ShelfButtonStyle
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let height = style.height
            let radius = height <= ShelfMetrics.Height.smallButton
                ? ShelfMetrics.Radius.chip
                : ShelfMetrics.Radius.control

            configuration.label
                .shelfFont(style.textStyle)
                .foregroundStyle(isEnabled ? style.foreground : ShelfColor.disabled)
                .padding(.horizontal, height <= ShelfMetrics.Height.smallButton ? 12 : 14)
                .frame(maxWidth: style.isFullWidth ? .infinity : nil)
                .frame(height: height)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(isEnabled ? style.background : ShelfColor.raised)
                )
                .overlay {
                    if let border = style.border {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(isEnabled ? border : ShelfColor.border, lineWidth: 1)
                    }
                }
                .opacity(configuration.isPressed ? 0.78 : 1)
                .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    fileprivate var textStyle: ShelfTextStyle {
        switch role {
        case .primary: height <= ShelfMetrics.Height.smallButton ? .smallStrong : .controlPrimary
        case .danger: height <= ShelfMetrics.Height.smallButton ? .smallStrong : .controlPrimary
        case .secondary: height <= ShelfMetrics.Height.smallButton ? .smallEmphasis : .bodyEmphasis
        case .quiet, .dangerGhost: .smallEmphasis
        }
    }

    fileprivate var foreground: Color {
        switch role {
        case .primary, .danger: ShelfColor.onAccent
        case .secondary, .quiet: ShelfColor.text
        case .dangerGhost: ShelfColor.danger.foreground
        }
    }

    fileprivate var background: Color {
        switch role {
        case .primary: ShelfColor.accent
        case .danger: ShelfColor.danger.foreground
        case .secondary: ShelfColor.raised
        case .quiet: ShelfColor.surface
        case .dangerGhost: .clear
        }
    }

    fileprivate var border: Color? {
        switch role {
        case .primary, .danger: nil
        case .secondary, .quiet: ShelfColor.controlBorder
        case .dangerGhost: ShelfColor.dangerBanner.border
        }
    }
}

extension ButtonStyle where Self == ShelfButtonStyle {
    static var shelfPrimary: ShelfButtonStyle { ShelfButtonStyle(role: .primary) }
    static var shelfSecondary: ShelfButtonStyle { ShelfButtonStyle(role: .secondary) }
    /// h38 — the Project page action row.
    static var shelfAction: ShelfButtonStyle { ShelfButtonStyle(role: .primary, height: ShelfMetrics.Height.action) }
    static var shelfActionSecondary: ShelfButtonStyle {
        ShelfButtonStyle(role: .secondary, height: ShelfMetrics.Height.action)
    }
    /// h30 — Remove, Disconnect, Show in Finder.
    static var shelfQuiet: ShelfButtonStyle { ShelfButtonStyle(role: .quiet, height: ShelfMetrics.Height.tinyButton) }
    static var shelfDanger: ShelfButtonStyle { ShelfButtonStyle(role: .danger, height: ShelfMetrics.Height.smallButton) }
    static var shelfDangerGhost: ShelfButtonStyle {
        ShelfButtonStyle(role: .dangerGhost, height: ShelfMetrics.Height.smallButton)
    }

    static func shelf(_ role: ShelfButtonRole, height: CGFloat = ShelfMetrics.Height.control, isFullWidth: Bool = false) -> ShelfButtonStyle {
        ShelfButtonStyle(role: role, height: height, isFullWidth: isFullWidth)
    }
}

/// Accent text with no chrome — `Show which clips`, `Start archiving`.
struct ShelfLinkButtonStyle: ButtonStyle {
    var size: ShelfTextStyle = .small

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .shelfFont(size)
            .foregroundStyle(configuration.isPressed ? ShelfColor.accentHover : ShelfColor.accent)
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == ShelfLinkButtonStyle {
    static var shelfLink: ShelfLinkButtonStyle { ShelfLinkButtonStyle() }
}

/// The 30×30 circular play button in a Library row, and the 40/52pt transport.
struct PlayButton: View {
    private let isPlaying: Bool
    private let isProminent: Bool
    private let diameter: CGFloat
    private let accessibilityTitle: String
    private let action: () -> Void

    init(
        isPlaying: Bool = false,
        isProminent: Bool = false,
        diameter: CGFloat = 30,
        accessibilityTitle: String = "Play",
        action: @escaping () -> Void
    ) {
        self.isPlaying = isPlaying
        self.isProminent = isProminent
        self.diameter = diameter
        self.accessibilityTitle = accessibilityTitle
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: diameter * 0.4))
                .foregroundStyle(isProminent ? ShelfColor.onAccent : ShelfColor.text2)
                .frame(width: diameter, height: diameter)
                .background(Circle().fill(isProminent ? ShelfColor.accent : Color.clear))
                .overlay {
                    if !isProminent {
                        Circle().strokeBorder(ShelfColor.circleBorder, lineWidth: 1)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPlaying ? "Pause" : accessibilityTitle)
    }
}

/// The 28pt circular controls that sit beside the play button: jump to start, skip, loop.
///
/// Same outlined circle as `PlayButton`'s quiet form, so the transport reads as one family. A
/// toggle (loop) turns accent when it is on and carries `.isSelected`, which is what VoiceOver
/// and the UI tests read the state from — a tinted glyph alone would say nothing.
struct TransportButton: View {
    private let symbol: String
    private let title: String
    private let isOn: Bool
    private let diameter: CGFloat
    private let action: () -> Void

    init(
        symbol: String,
        title: String,
        isOn: Bool = false,
        diameter: CGFloat = 28,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.title = title
        self.isOn = isOn
        self.diameter = diameter
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: diameter * 0.42))
                .foregroundStyle(isOn ? ShelfColor.accent : ShelfColor.text2)
                .frame(width: diameter, height: diameter)
                .overlay {
                    Circle().strokeBorder(
                        isOn ? ShelfColor.accent : ShelfColor.circleBorder,
                        lineWidth: 1)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .help(title)
    }
}

#Preview("Buttons") {
    VStack(alignment: .leading, spacing: 16) {
        ShelfSectionLabel("Header")
        HStack(spacing: 8) {
            Button("Rescan") {}.buttonStyle(.shelfSecondary)
            Button("Back up 4 changed") {}.buttonStyle(.shelfPrimary)
        }
        ShelfSectionLabel("Project actions (h38)")
        HStack(spacing: 8) {
            Button("Open v4 in Live") {}.buttonStyle(.shelfAction)
            Button("Show in Finder") {}.buttonStyle(.shelfActionSecondary)
            Button("Archive\(ShelfGlyph.ellipsis)") {}.buttonStyle(.shelfActionSecondary)
        }
        ShelfSectionLabel("Small")
        HStack(spacing: 8) {
            Button("Remove") {}.buttonStyle(.shelfQuiet)
            Button("Disconnect") {}.buttonStyle(.shelfQuiet)
            Button("Open in Live") {}.buttonStyle(.shelfDanger)
            Button("See which clips") {}.buttonStyle(.shelfDangerGhost)
            Button("Show which clips") {}.buttonStyle(.shelfLink)
        }
        ShelfSectionLabel("Transport")
        HStack(spacing: 12) {
            PlayButton {}
            PlayButton(isProminent: true) {}
            PlayButton(isPlaying: true, isProminent: true, diameter: 40) {}
            PlayButton(isPlaying: true, isProminent: true, diameter: 52) {}
            TransportButton(symbol: "backward.end.fill", title: "Jump to start") {}
            TransportButton(symbol: "gobackward.10", title: "Back 10 seconds") {}
            TransportButton(symbol: "goforward.10", title: "Forward 10 seconds") {}
            TransportButton(symbol: "repeat", title: "Loop", isOn: true) {}
        }
    }
    .padding(20)
    .shelfTheme()
    .frame(width: 620)
}
