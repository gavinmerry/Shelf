import SwiftUI

/// Off: `#1A1C20` with a `#2C2F36` border. On: accent border over `#2B2414`
/// with `#F2C46B` text. Apply it to a `Button`, a `Menu` or a `Toggle` so the
/// native control keeps its behaviour.
struct ShelfFilterChipStyle: ButtonStyle {
    var isOn: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .shelfFont(.small)
            .foregroundStyle(isOn ? ShelfColor.warning.foreground : ShelfColor.text2)
            .padding(.horizontal, 10)
            .frame(height: ShelfMetrics.Height.chip)
            .background(
                RoundedRectangle(cornerRadius: ShelfMetrics.Radius.chip, style: .continuous)
                    .fill(isOn ? ShelfColor.warning.background : ShelfColor.raisedAlt)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ShelfMetrics.Radius.chip, style: .continuous)
                    .strokeBorder(isOn ? ShelfColor.accent : ShelfColor.controlBorder, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(RoundedRectangle(cornerRadius: ShelfMetrics.Radius.chip, style: .continuous))
    }
}

extension ButtonStyle where Self == ShelfFilterChipStyle {
    static func shelfFilterChip(isOn: Bool = false) -> ShelfFilterChipStyle {
        ShelfFilterChipStyle(isOn: isOn)
    }
}

struct FilterChip: View {
    private let title: String
    private let isOn: Bool
    private let showsMenuIndicator: Bool
    private let action: () -> Void

    init(_ title: String, isOn: Bool = false, showsMenuIndicator: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.isOn = isOn
        self.showsMenuIndicator = showsMenuIndicator
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if showsMenuIndicator {
                    Text(ShelfGlyph.chevronDown).shelfFont(.small)
                }
            }
        }
        .buttonStyle(.shelfFilterChip(isOn: isOn))
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

/// Rounded-999 pill. Tags read `#techno`; the leading `#` is added for you.
struct TagChip: View {
    private let name: String
    private let isSelected: Bool
    private let onRemove: (() -> Void)?

    init(_ name: String, isSelected: Bool = false, onRemove: (() -> Void)? = nil) {
        self.name = name
        self.isSelected = isSelected
        self.onRemove = onRemove
    }

    private var label: String { name.hasPrefix("#") ? name : "#\(name)" }

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .shelfFont(.small)
                .foregroundStyle(isSelected ? ShelfColor.text : ShelfColor.text2)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(ShelfColor.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(label)")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(isSelected ? ShelfColor.rowSelection : ShelfColor.fill)
        )
        .overlay {
            if isSelected {
                Capsule(style: .continuous).strokeBorder(ShelfColor.accent, lineWidth: 1)
            }
        }
        .fixedSize()
    }
}

/// The dashed `+ tag` affordance.
struct AddTagChip: View {
    var title: String = "+ tag"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .shelfFont(.small)
                .foregroundStyle(ShelfColor.muted)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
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
        .accessibilityLabel("Add tag")
    }
}

/// Deliberately radius 6, not a pill — plugin chips are a different shape from
/// tag chips in the mockup.
struct PluginChip: View {
    private let name: String
    private let instanceCount: Int?
    private let isMissing: Bool
    private let isOverflow: Bool

    init(_ name: String, instanceCount: Int? = nil, isMissing: Bool = false) {
        self.name = name
        self.instanceCount = instanceCount
        self.isMissing = isMissing
        self.isOverflow = false
    }

    /// `+4 Live devices`, `+21 more` — a muted truncation affordance.
    static func overflow(_ text: String) -> PluginChip {
        PluginChip(overflowText: text)
    }

    private init(overflowText: String) {
        self.name = overflowText
        self.instanceCount = nil
        self.isMissing = false
        self.isOverflow = true
    }

    private var label: String {
        if isMissing { return "\(name)\(ShelfGlyph.separator)not installed" }
        if let instanceCount { return "\(name) \(ShelfGlyph.times)\(instanceCount)" }
        return name
    }

    private var foreground: Color {
        if isMissing { return ShelfColor.danger.foreground }
        if isOverflow { return ShelfColor.muted }
        return ShelfColor.text2
    }

    var body: some View {
        Text(label)
            .shelfFont(.small)
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: ShelfMetrics.Radius.chip, style: .continuous)
                    .fill(isMissing ? ShelfColor.danger.background : ShelfColor.fill)
            )
            .fixedSize()
    }
}

#Preview("Chips") {
    VStack(alignment: .leading, spacing: 18) {
        VStack(alignment: .leading, spacing: 8) {
            ShelfSectionLabel("Filter chips")
            HStack(spacing: 8) {
                FilterChip("All", isOn: true) {}
                FilterChip("Instruments") {}
                FilterChip("Key: any", showsMenuIndicator: true) {}
                FilterChip("BPM: 120\(ShelfGlyph.enDash)130", showsMenuIndicator: true) {}
                FilterChip("Uses plugin\(ShelfGlyph.ellipsis)") {}
            }
            Menu("Sorted by last modified") {
                Button("Last modified") {}
                Button("Name") {}
            }
            .menuStyle(.button)
            .buttonStyle(.shelfFilterChip())
            .fixedSize()
        }
        VStack(alignment: .leading, spacing: 8) {
            ShelfSectionLabel("Tag chips")
            HStack(spacing: 6) {
                TagChip("techno")
                TagChip("ep-2027", isSelected: true)
                TagChip("collab", onRemove: {})
                AddTagChip {}
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            ShelfSectionLabel("Plugin chips")
            HStack(spacing: 6) {
                PluginChip("Serum", instanceCount: 3)
                PluginChip("Pro-Q 3", instanceCount: 11)
                PluginChip("RC-20", isMissing: true)
                PluginChip.overflow("+4 Live devices")
            }
        }
    }
    .padding(20)
    .shelfTheme()
    .frame(width: 640)
}
