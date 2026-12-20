import SwiftUI

enum ShelfMetrics {
    enum Radius {
        static let pill: CGFloat = 999
        static let chip: CGFloat = 6
        static let control: CGFloat = 8
        static let card: CGFloat = 10
        static let panel: CGFloat = 12
    }

    enum Height {
        static let control: CGFloat = 36
        static let action: CGFloat = 38
        static let chip: CGFloat = 30
        static let smallButton: CGFloat = 32
        static let tinyButton: CGFloat = 30
        static let tableRow: CGFloat = 52
        static let header: CGFloat = 61
        static let playerBar: CGFloat = 69
    }

    enum Spacing {
        static let hairline: CGFloat = 1
        static let xs: CGFloat = 2
        static let s: CGFloat = 6
        static let m: CGFloat = 8
        static let l: CGFloat = 12
        static let xl: CGFloat = 14
        static let xxl: CGFloat = 20
        static let group: CGFloat = 20
    }

    enum Padding {
        static let panel: CGFloat = 18
        static let card: CGFloat = 14
        static let inset: CGFloat = 10
        static let screen: CGFloat = 20
    }

    enum Width {
        static let sidebar: CGFloat = 230
        static let detailPanel: CGFloat = 400
        static let contentColumn: CGFloat = 1400
        static let settingsColumn: CGFloat = 1200
    }
}

/// The five background levels the mockup actually uses, with their matching
/// corner radius, stroke and padding.
enum ShelfSurface: Sendable, CaseIterable {
    /// `#16171B` with a `#25272D` border, radius 12 — the big section panels.
    case panel
    /// `#16171B` with a `#25272D` border, radius 10 — stat cards.
    case card
    /// `#1E2025`, no border, radius 8 — inner rows, tiles, inputs.
    case inset
    /// `#131417`, no border, radius 8 — waveform and meter surfaces.
    case sunken
    /// No fill, no border.
    case plain

    var fill: Color {
        switch self {
        case .panel, .card: ShelfColor.surface
        case .inset: ShelfColor.raised
        case .sunken: ShelfColor.sunken
        case .plain: .clear
        }
    }

    var stroke: Color? {
        switch self {
        case .panel, .card: ShelfColor.border
        case .inset, .sunken, .plain: nil
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .panel: ShelfMetrics.Radius.panel
        case .card: ShelfMetrics.Radius.card
        case .inset, .sunken: ShelfMetrics.Radius.control
        case .plain: 0
        }
    }

    var padding: CGFloat {
        switch self {
        case .panel: ShelfMetrics.Padding.panel
        case .card: ShelfMetrics.Padding.card
        case .inset: ShelfMetrics.Padding.inset
        case .sunken, .plain: 0
        }
    }
}

extension View {
    func shelfSurface(_ surface: ShelfSurface) -> some View {
        background(
            RoundedRectangle(cornerRadius: surface.cornerRadius, style: .continuous)
                .fill(surface.fill)
        )
        .overlay {
            if let stroke = surface.stroke {
                RoundedRectangle(cornerRadius: surface.cornerRadius, style: .continuous)
                    .strokeBorder(stroke, lineWidth: 1)
            }
        }
    }

    /// Dark appearance, accent tint and the window background in one place.
    func shelfTheme() -> some View {
        self
            .shelfFont(.body)
            .foregroundStyle(ShelfColor.text)
            .tint(ShelfColor.accent)
            .background(ShelfColor.background)
            .preferredColorScheme(.dark)
    }
}

struct ShelfDivider: View {
    var color: Color = ShelfColor.hairline

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: ShelfMetrics.Spacing.hairline)
            .accessibilityHidden(true)
    }
}
