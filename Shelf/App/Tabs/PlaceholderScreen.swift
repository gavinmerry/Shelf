import SwiftUI

/// What a tab shows until its screen is built. Deliberately says so rather than imitating the
/// finished screen with invented data.
struct PlaceholderScreen: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        EmptyStateView(symbol: symbol, title: title, message: detail)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ShelfColor.background)
    }
}
