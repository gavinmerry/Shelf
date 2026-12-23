import SwiftUI

struct StarRating: View {
    @Binding private var rating: Int
    private let maximum: Int
    private let starSize: CGFloat
    private let isEditable: Bool

    @State private var hoveredValue: Int?
    @FocusState private var isFocused: Bool

    init(rating: Binding<Int>, maximum: Int = 5, starSize: CGFloat = 13) {
        self._rating = rating
        self.maximum = maximum
        self.starSize = starSize
        self.isEditable = true
    }

    init(rating: Int, maximum: Int = 5, starSize: CGFloat = 13) {
        self._rating = .constant(rating)
        self.maximum = maximum
        self.starSize = starSize
        self.isEditable = false
    }

    private var displayedValue: Int { hoveredValue ?? rating }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...maximum, id: \.self) { value in
                star(at: value)
            }
        }
        .padding(.horizontal, isEditable ? 3 : 0)
        .padding(.vertical, isEditable ? 1 : 0)
        .overlay {
            if isEditable, isFocused {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(ShelfColor.accent, lineWidth: 1)
            }
        }
        .focusable(isEditable)
        .focused($isFocused)
        .onKeyPress(.leftArrow) { adjust(by: -1) }
        .onKeyPress(.rightArrow) { adjust(by: 1) }
        .accessibilityElement(children: .ignore)
        // Collapsing the stars into one element is right — nobody wants to hear five buttons —
        // but on its own it leaves an element with no role, and a roleless group carries no
        // value: `.accessibilityValue` below was silently dropped, so the rating could not be
        // read back at all, by VoiceOver or by a test (#3). The static-text trait gives it a
        // role that does carry a value, without the frame distortion that
        // `.accessibilityRepresentation(Slider)` brings — that reports a 301pt-wide element
        // over a 90pt control, which puts the fifth star outside its own frame.
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("Rating")
        .accessibilityValue(valueDescription)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: _ = adjust(by: 1)
            case .decrement: _ = adjust(by: -1)
            @unknown default: break
            }
        }
    }

    /// What the control reports to VoiceOver and to anything else reading the interface.
    private var valueDescription: String {
        rating == 0 ? "Not rated" : "\(rating) out of \(maximum)"
    }

    @ViewBuilder
    private func star(at value: Int) -> some View {
        let filled = value <= displayedValue
        let glyph = Image(systemName: "star.fill")
            .font(.system(size: starSize))
            .foregroundStyle(filled ? ShelfColor.accent : ShelfColor.starEmpty)

        if isEditable {
            Button {
                rating = (rating == value) ? 0 : value
            } label: {
                glyph.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { inside in
                hoveredValue = inside ? value : (hoveredValue == value ? nil : hoveredValue)
            }
            .help("Rate \(value) out of \(maximum)")
        } else {
            glyph
        }
    }

    private func adjust(by delta: Int) -> KeyPress.Result {
        guard isEditable else { return .ignored }
        rating = min(maximum, max(0, rating + delta))
        return .handled
    }
}

#Preview("Star rating") {
    StarRatingPreviewHost()
        .padding(20)
        .shelfTheme()
        .frame(width: 320)
}

private struct StarRatingPreviewHost: View {
    @State private var rating = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ShelfSectionLabel("Editable")
            StarRating(rating: $rating)
            ShelfSectionLabel("Read only")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(0...5, id: \.self) { StarRating(rating: $0) }
            }
            ShelfSectionLabel("Large")
            StarRating(rating: $rating, starSize: 20)
        }
    }
}
