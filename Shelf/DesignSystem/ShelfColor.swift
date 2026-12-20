import AppKit
import SwiftUI

struct ShelfPalette: Sendable {
    struct Pair: Sendable {
        let foreground: UInt32
        let background: UInt32
    }

    struct BannerTones: Sendable {
        let background: UInt32
        let border: UInt32
        let title: UInt32
        let body: UInt32
        let icon: UInt32
    }

    let background: UInt32
    let surface: UInt32
    let sidebar: UInt32
    let raised: UInt32
    let raisedAlt: UInt32
    let sunken: UInt32
    let fill: UInt32
    let rowSelection: UInt32

    let border: UInt32
    let controlBorder: UInt32
    let hairline: UInt32
    let dashedBorder: UInt32
    let circleBorder: UInt32

    let text: UInt32
    let text2: UInt32
    let muted: UInt32
    let disabled: UInt32

    let accent: UInt32
    let accentHover: UInt32
    let onAccent: UInt32

    let danger: Pair
    let warning: Pair
    let ok: Pair
    let info: Pair
    let neutral: Pair

    let dangerBanner: BannerTones
    let warningBanner: BannerTones
    let infoBanner: BannerTones

    let statusIdea: Pair
    let statusInProgress: Pair
    let statusMixing: Pair
    let statusFinished: Pair
    let statusArchived: Pair

    let starEmpty: UInt32
    let waveformPlayed: UInt32
    let waveformUnplayed: UInt32
    let waveformPlayhead: UInt32
    let meterTrack: UInt32
    let meterFill: UInt32
    let soundCloud: UInt32
}

extension ShelfPalette {
    static let dark = ShelfPalette(
        background: 0x11_12_15,
        surface: 0x16_17_1B,
        sidebar: 0x14_15_19,
        raised: 0x1E_20_25,
        raisedAlt: 0x1A_1C_20,
        sunken: 0x13_14_17,
        fill: 0x23_25_2B,
        rowSelection: 0x1C_1E_23,

        border: 0x25_27_2D,
        controlBorder: 0x2C_2F_36,
        hairline: 0x1E_20_25,
        dashedBorder: 0x3A_3D_45,
        circleBorder: 0x34_37_3F,

        text: 0xE6_E7_EA,
        text2: 0xC9_CB_D1,
        muted: 0x9A_9D_A5,
        disabled: 0x6A_6D_75,

        accent: 0xF2_A5_41,
        accentHover: 0xFF_C2_77,
        onAccent: 0x11_12_15,

        danger: Pair(foreground: 0xFF_8A_65, background: 0x3A_1F_18),
        warning: Pair(foreground: 0xF2_C4_6B, background: 0x2B_24_14),
        ok: Pair(foreground: 0x7F_D6_A0, background: 0x1F_2B_22),
        info: Pair(foreground: 0x7C_C0_F5, background: 0x1E_2A_36),
        neutral: Pair(foreground: 0x9A_9D_A5, background: 0x23_25_2B),

        dangerBanner: BannerTones(
            background: 0x3A_1F_18,
            border: 0x6B_34_26,
            title: 0xFF_B1_99,
            body: 0xE6_C2_B6,
            icon: 0xFF_8A_65
        ),
        warningBanner: BannerTones(
            background: 0x2B_24_14,
            border: 0x2B_24_14,
            title: 0xF2_C4_6B,
            body: 0xF2_C4_6B,
            icon: 0xF2_C4_6B
        ),
        infoBanner: BannerTones(
            background: 0x1A_1F_2B,
            border: 0x2C_3A_52,
            title: 0xB9_DD_FA,
            body: 0xAF_C3_D9,
            icon: 0x7C_C0_F5
        ),

        statusIdea: Pair(foreground: 0x7C_C0_F5, background: 0x1E_2A_36),
        statusInProgress: Pair(foreground: 0x7F_D6_A0, background: 0x1F_2B_22),
        statusMixing: Pair(foreground: 0xF2_C4_6B, background: 0x2B_24_14),
        statusFinished: Pair(foreground: 0xC7_B6_FF, background: 0x26_21_3A),
        statusArchived: Pair(foreground: 0xA4_A7_AF, background: 0x23_25_2B),

        starEmpty: 0x4A_4D_55,
        waveformPlayed: 0xF2_A5_41,
        waveformUnplayed: 0x3A_3D_45,
        waveformPlayhead: 0xE6_E7_EA,
        meterTrack: 0x23_25_2B,
        meterFill: 0x6F_CF_97,
        soundCloud: 0xFF_8A_3D
    )

    /// Shelf ships dark-only. Replacing this with a real light palette is the
    /// only change needed to make every token appearance-aware.
    static let light = dark
}

struct ShelfColorPair: Sendable, Equatable {
    let foreground: Color
    let background: Color
}

struct ShelfBannerColors: Sendable, Equatable {
    let background: Color
    let border: Color
    let title: Color
    let body: Color
    let icon: Color
}

enum ShelfColor {
    static let background = resolve { $0.background }
    static let surface = resolve { $0.surface }
    static let sidebar = resolve { $0.sidebar }
    static let raised = resolve { $0.raised }
    static let raisedAlt = resolve { $0.raisedAlt }
    static let sunken = resolve { $0.sunken }
    static let fill = resolve { $0.fill }
    static let rowSelection = resolve { $0.rowSelection }

    static let border = resolve { $0.border }
    static let controlBorder = resolve { $0.controlBorder }
    static let hairline = resolve { $0.hairline }
    static let dashedBorder = resolve { $0.dashedBorder }
    static let circleBorder = resolve { $0.circleBorder }

    static let text = resolve { $0.text }
    static let text2 = resolve { $0.text2 }
    static let muted = resolve { $0.muted }
    static let disabled = resolve { $0.disabled }

    static let accent = resolve { $0.accent }
    static let accentHover = resolve { $0.accentHover }
    static let onAccent = resolve { $0.onAccent }

    static let danger = resolvePair { $0.danger }
    static let warning = resolvePair { $0.warning }
    static let ok = resolvePair { $0.ok }
    static let info = resolvePair { $0.info }
    static let neutral = resolvePair { $0.neutral }

    static let dangerBanner = resolveBanner { $0.dangerBanner }
    static let warningBanner = resolveBanner { $0.warningBanner }
    static let infoBanner = resolveBanner { $0.infoBanner }

    static let statusIdea = resolvePair { $0.statusIdea }
    static let statusInProgress = resolvePair { $0.statusInProgress }
    static let statusMixing = resolvePair { $0.statusMixing }
    static let statusFinished = resolvePair { $0.statusFinished }
    static let statusArchived = resolvePair { $0.statusArchived }

    static let starEmpty = resolve { $0.starEmpty }
    static let waveformPlayed = resolve { $0.waveformPlayed }
    static let waveformUnplayed = resolve { $0.waveformUnplayed }
    static let waveformPlayhead = resolve { $0.waveformPlayhead }
    static let meterTrack = resolve { $0.meterTrack }
    static let meterFill = resolve { $0.meterFill }
    static let soundCloud = resolve { $0.soundCloud }

    static func resolve(_ pick: (ShelfPalette) -> UInt32) -> Color {
        dynamic(dark: pick(.dark), light: pick(.light))
    }

    static func resolvePair(_ pick: (ShelfPalette) -> ShelfPalette.Pair) -> ShelfColorPair {
        let dark = pick(.dark)
        let light = pick(.light)
        return ShelfColorPair(
            foreground: dynamic(dark: dark.foreground, light: light.foreground),
            background: dynamic(dark: dark.background, light: light.background)
        )
    }

    static func resolveBanner(_ pick: (ShelfPalette) -> ShelfPalette.BannerTones) -> ShelfBannerColors {
        let dark = pick(.dark)
        let light = pick(.light)
        return ShelfBannerColors(
            background: dynamic(dark: dark.background, light: light.background),
            border: dynamic(dark: dark.border, light: light.border),
            title: dynamic(dark: dark.title, light: light.title),
            body: dynamic(dark: dark.body, light: light.body),
            icon: dynamic(dark: dark.icon, light: light.icon)
        )
    }

    private static func dynamic(dark: UInt32, light: UInt32) -> Color {
        guard dark != light else { return Color(nsColor: NSColor(shelfRGB: dark)) }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(shelfRGB: isDark ? dark : light)
        })
    }
}

private extension NSColor {
    convenience init(shelfRGB rgb: UInt32) {
        self.init(
            srgbRed: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

#Preview("Colour tokens") {
    ScrollView {
        VStack(alignment: .leading, spacing: 14) {
            swatchRow("Surfaces", [
                ("background", ShelfColor.background),
                ("surface", ShelfColor.surface),
                ("sidebar", ShelfColor.sidebar),
                ("raised", ShelfColor.raised),
                ("raisedAlt", ShelfColor.raisedAlt),
                ("sunken", ShelfColor.sunken),
                ("fill", ShelfColor.fill),
                ("rowSelection", ShelfColor.rowSelection),
            ])
            swatchRow("Lines", [
                ("border", ShelfColor.border),
                ("controlBorder", ShelfColor.controlBorder),
                ("dashedBorder", ShelfColor.dashedBorder),
                ("circleBorder", ShelfColor.circleBorder),
            ])
            swatchRow("Text", [
                ("text", ShelfColor.text),
                ("text2", ShelfColor.text2),
                ("muted", ShelfColor.muted),
                ("disabled", ShelfColor.disabled),
            ])
            swatchRow("Accent", [
                ("accent", ShelfColor.accent),
                ("accentHover", ShelfColor.accentHover),
                ("meterFill", ShelfColor.meterFill),
                ("soundCloud", ShelfColor.soundCloud),
            ])
            pairRow("Semantic", [
                ("danger", ShelfColor.danger),
                ("warning", ShelfColor.warning),
                ("ok", ShelfColor.ok),
                ("info", ShelfColor.info),
                ("neutral", ShelfColor.neutral),
            ])
            pairRow("Status", [
                ("Idea", ShelfColor.statusIdea),
                ("In progress", ShelfColor.statusInProgress),
                ("Mixing", ShelfColor.statusMixing),
                ("Finished", ShelfColor.statusFinished),
                ("Archived", ShelfColor.statusArchived),
            ])
        }
        .padding(20)
    }
    .shelfTheme()
    .frame(width: 560, height: 620)
}

@MainActor @ViewBuilder
private func swatchRow(_ title: String, _ items: [(String, Color)]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        ShelfSectionLabel(title)
        HStack(spacing: 8) {
            ForEach(items, id: \.0) { item in
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(item.1)
                        .frame(width: 58, height: 34)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ShelfColor.controlBorder))
                    Text(item.0).shelfFont(.microLabel).foregroundStyle(ShelfColor.muted)
                }
            }
        }
    }
}

@MainActor @ViewBuilder
private func pairRow(_ title: String, _ items: [(String, ShelfColorPair)]) -> some View {
    VStack(alignment: .leading, spacing: 6) {
        ShelfSectionLabel(title)
        HStack(spacing: 8) {
            ForEach(items, id: \.0) { item in
                Text(item.0)
                    .shelfFont(.smallEmphasis)
                    .foregroundStyle(item.1.foreground)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(item.1.background))
            }
        }
    }
}
