import SwiftUI

/// An inline search field for places that are not the window toolbar. Prefer
/// `.searchable(placement: .toolbar)` for the Library's global search; use this
/// for in-panel searches such as "Search archived…".
struct ShelfSearchField: View {
    @Binding private var text: String
    private let prompt: String
    private let label: String
    private let height: CGFloat
    private let onSubmit: (() -> Void)?
    private let focusRequests: Int

    @FocusState private var isFocused: Bool

    init(
        text: Binding<String>,
        prompt: String,
        label: String = "Search",
        height: CGFloat = ShelfMetrics.Height.control,
        /// A counter something outside the field bumps to ask for focus — `/` and Edit ▸ Find
        /// (GitHub #8). The field keeps its `@FocusState` private; this is the request, not the
        /// focus itself, so no caller has to own a focus binding it does not otherwise need.
        focusRequests: Int = 0,
        onSubmit: (() -> Void)? = nil
    ) {
        self._text = text
        self.prompt = prompt
        self.label = label
        self.height = height
        self.focusRequests = focusRequests
        self.onSubmit = onSubmit
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(ShelfColor.muted)
                .accessibilityHidden(true)

            TextField(
                label,
                text: $text,
                prompt: Text(prompt).foregroundStyle(ShelfColor.muted)
            )
            .textFieldStyle(.plain)
            .labelsHidden()
            .shelfFont(.body)
            .foregroundStyle(ShelfColor.text)
            .focused($isFocused)
            .onSubmit { onSubmit?() }
            // Only on a *change*, so the initial 0 does not steal focus at launch — the window
            // should open on the table, not in the search box.
            .onChange(of: focusRequests) { _, _ in isFocused = true }
            // Escape clears, which is what a macOS search field does — and it has to live here
            // rather than with the window's other single-key bindings (`ShelfKeyboard`). This
            // field sits in the window **toolbar**, which is not inside the view those are
            // attached to, so the window never sees the key while the field has focus. Returning
            // `.ignored` when there is nothing to clear lets Escape carry on to whatever else
            // wants it, such as closing the project page.
            .onKeyPress(.escape) {
                guard !text.isEmpty else { return .ignored }
                text = ""
                return .handled
            }

            if !text.isEmpty {
                Button {
                    text = ""
                    isFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(ShelfColor.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: ShelfMetrics.Radius.control, style: .continuous)
                .fill(ShelfColor.raised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ShelfMetrics.Radius.control, style: .continuous)
                .strokeBorder(isFocused ? ShelfColor.accent : ShelfColor.controlBorder, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
        // This label is load-bearing: without it the text field disappears from the
        // accessibility tree entirely (XCUITest finds no TextField at all, and VoiceOver would
        // fare no better). The cost is that the clear button inherits it and announces as
        // "Search" rather than "Clear search" — the lesser of the two problems.
        .accessibilityLabel(label)
    }
}

/// `#1E2025` text container with the control border — notes, descriptions.
struct ShelfTextArea: View {
    @Binding private var text: String
    private let prompt: String?
    private let minHeight: CGFloat

    @FocusState private var isFocused: Bool

    init(text: Binding<String>, prompt: String? = nil, minHeight: CGFloat = 64) {
        self._text = text
        self.prompt = prompt
        self.minHeight = minHeight
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty, let prompt {
                Text(prompt)
                    .shelfFont(.body)
                    .foregroundStyle(ShelfColor.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .shelfFont(.body)
                .foregroundStyle(ShelfColor.text)
                .focused($isFocused)
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
        }
        .frame(minHeight: minHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: ShelfMetrics.Radius.control, style: .continuous)
                .fill(ShelfColor.raised)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ShelfMetrics.Radius.control, style: .continuous)
                .strokeBorder(isFocused ? ShelfColor.accent : ShelfColor.controlBorder, lineWidth: 1)
        )
    }
}

#Preview("Search and text") {
    SearchPreviewHost()
        .padding(20)
        .shelfTheme()
        .frame(width: 460)
}

private struct SearchPreviewHost: View {
    @State private var empty = ""
    @State private var filled = "night bus"
    @State private var notes = "Kick too boomy at 1:40 drop. Try sidechain on the pad."

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ShelfSearchField(
                text: $empty,
                prompt: "Search projects, plugins, samples, notes\(ShelfGlyph.ellipsis)",
                label: "Search projects"
            )
            ShelfSearchField(text: $filled, prompt: "Search archived\(ShelfGlyph.ellipsis)", height: ShelfMetrics.Height.chip)
            ShelfSectionLabel("Notes")
            ShelfTextArea(text: $notes, prompt: "Add a note\(ShelfGlyph.ellipsis)")
        }
    }
}
