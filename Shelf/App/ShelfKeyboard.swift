import AppKit
import ShelfCore
import SwiftUI

/// What a single-key press should do, decided without touching a view (GitHub #8).
///
/// Every binding here is a **bare key**, which is the whole difficulty: a bare key is also what a
/// text field wants. Space types a space, the arrows move a cursor, Escape and Return mean
/// something to a field that has focus.
///
/// **`onKeyPress` on an ancestor is not enough to stay out of their way.** The first version of
/// this relied on SwiftUI offering the event to the focused view first and only walking outward if
/// it returned `.ignored`. That holds for some keys and not others, and the difference is not
/// documented: a focused `TextField` does consume Space, but it does **not** consume Return —
/// `onSubmit` fires and the key still reaches the ancestor. So this handler opened the selected
/// project instead of committing the tag being typed, and `PersistenceUITests` caught it. Which
/// keys bubble is exactly the kind of thing that should not be guessed at per key.
///
/// So the window asks AppKit directly: if the key window's first responder is a text editor,
/// nothing here fires. That is one rule covering all five keys rather than five assumptions about
/// SwiftUI's internals, and it is what `DESIGN.md` §2 means by AppKit where SwiftUI falls short.
///
/// `StarRating` is a separate matter and still works the way the first version assumed: it claims
/// the arrows through its own `onKeyPress` (`StarRating.swift`) and genuinely does return
/// `.handled`, so it keeps winning while focused without anything here knowing about it.
///
/// That is also why none of these are menu-bar key equivalents. `NSMenu` matches a key equivalent
/// *before* the responder chain sees it, so a Play/Pause item bound to Space would eat the space
/// out of a search box or a to-do note. The Playback menu in `ShelfCommands` therefore carries the
/// same actions as clickable items with no bare-key shortcut, and the keys live here.
enum ShelfKeyAction: Equatable {
    case togglePlayPause
    case focusSearch
    case clearSearch
    case closeProject
    case seek(by: TimeInterval)
    case openSelectedProject(id: Int64)
}

/// The state a key press is decided against. A struct rather than arguments so the resolver reads
/// as one decision and a test can describe a situation in one literal.
struct ShelfKeyContext: Equatable {
    /// Whether a bounce is loaded in the engine. Space does nothing without one — there is no
    /// "start the first bounce" behaviour, because which bounce that would be is ambiguous.
    var hasLoadedBounce: Bool = false
    var searchText: String = ""
    var isShowingProjectPage: Bool = false
    /// The Library table's selected row, if any.
    var selectedProjectID: Int64?
}

enum ShelfKeyboard {
    /// How far an arrow key seeks. The same ten seconds the panel's skip buttons use, because #9
    /// put them on screen first and two different step sizes for "the same action, keyboard or
    /// mouse" would be a bug report waiting to happen.
    static let seekSeconds: TimeInterval = 10

    /// `nil` means "not ours" — the caller reports `.ignored` and the key carries on outward.
    static func action(for key: KeyEquivalent, in context: ShelfKeyContext) -> ShelfKeyAction? {
        switch key {
        case .space:
            // Only when there is something to play. Otherwise the key is better left to whatever
            // else might want it than swallowed into a no-op.
            return context.hasLoadedBounce ? .togglePlayPause : nil

        case "/":
            return .focusSearch

        case .escape:
            // Clearing a search the user can see is the more urgent of the two, and on the project
            // page there is no search box on screen to clear.
            if !context.searchText.isEmpty && !context.isShowingProjectPage { return .clearSearch }
            return context.isShowingProjectPage ? .closeProject : nil

        case .leftArrow:
            return context.hasLoadedBounce ? .seek(by: -seekSeconds) : nil

        case .rightArrow:
            return context.hasLoadedBounce ? .seek(by: seekSeconds) : nil

        case .return:
            // Only from the table. On the project page Return belongs to whatever is focused
            // there, and re-opening the project already open would do nothing visible anyway.
            guard !context.isShowingProjectPage, let id = context.selectedProjectID else { return nil }
            return .openSelectedProject(id: id)

        default:
            return nil
        }
    }
}

/// Applies `ShelfKeyboard`'s bindings to the window's content.
///
/// Attached once, in `RootView`, rather than per screen: the transport belongs to the window, and
/// a per-screen copy would mean Space working on the Library and silently not on Settings.
struct ShelfKeyboardShortcuts: ViewModifier {
    let model: AppModel
    let player: BouncePlayer

    func body(content: Content) -> some View {
        content
            // Key presses are delivered to the focus system, so the container has to be able to
            // hold focus for an ancestor handler to ever see one. The ring is suppressed because
            // this is the whole window, not a control.
            .focusable()
            .focusEffectDisabled()
            .onKeyPress(.space) { handle(.space) }
            .onKeyPress("/") { handle("/") }
            .onKeyPress(.escape) { handle(.escape) }
            .onKeyPress(.leftArrow) { handle(.leftArrow) }
            .onKeyPress(.rightArrow) { handle(.rightArrow) }
            .onKeyPress(.return) { handle(.return) }
    }

    private var context: ShelfKeyContext {
        ShelfKeyContext(
            hasLoadedBounce: player.currentBounce != nil,
            searchText: model.searchText,
            isShowingProjectPage: model.openProjectID != nil,
            selectedProjectID: model.selectedProjectID)
    }

    private func handle(_ key: KeyEquivalent) -> KeyPress.Result {
        // Typing wins, with one exception. See the note on the enum above: this cannot be left to
        // SwiftUI's own bubbling, because Return reaches an ancestor even from a focused
        // TextField.
        //
        // **Escape is exempt, deliberately.** Backing out is the whole purpose of the key, and
        // clearing a search box you are typing in is the standard macOS behaviour — guarding it
        // would break the one case where it is most wanted. It is safe to let through because
        // `ShelfKeyboard.action` already returns something only when there is a search to clear
        // or a project page to close; with neither, Escape falls through untouched.
        if key != .escape, ShelfKeyboardShortcuts.isTextEntryFocused { return .ignored }
        guard let action = ShelfKeyboard.action(for: key, in: context) else { return .ignored }
        perform(action)
        return .handled
    }

    /// Whether the key window is currently editing text.
    ///
    /// A SwiftUI `TextField` or `TextEditor` being edited makes the window's **field editor** —
    /// an `NSTextView` — the first responder, not the control itself, which is why this looks for
    /// a text view rather than for `NSTextField`. `isEditable` matters: a selectable-but-read-only
    /// text view is not somebody typing, and Space should still play.
    static var isTextEntryFocused: Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if let textView = responder as? NSTextView { return textView.isEditable }
        // A plain NSTextField only becomes first responder itself when it is not being edited,
        // but check it anyway rather than depend on that.
        if let field = responder as? NSTextField { return field.isEditable }
        return false
    }

    private func perform(_ action: ShelfKeyAction) {
        switch action {
        case .togglePlayPause:
            player.togglePlayPause()
        case .focusSearch:
            model.focusSearch()
        case .clearSearch:
            model.searchText = ""
        case .closeProject:
            model.closeProject()
        case let .seek(delta):
            player.seek(to: max(0, player.position + delta))
        case let .openSelectedProject(id):
            model.openProject(id: id)
        }
    }
}

extension View {
    func shelfKeyboardShortcuts(model: AppModel, player: BouncePlayer) -> some View {
        modifier(ShelfKeyboardShortcuts(model: model, player: player))
    }
}

// MARK: - Reaching the window's player from the menu bar

/// The window's transport, published to the scene so `ShelfCommands` can drive it.
///
/// `ShelfCommands` is built from `AppStartup`, which does not own the player — `RootView` does,
/// one per window. Moving it up to `AppStartup` would make it app-wide and quietly break the day
/// there is a second window; a focused scene value keeps it where it belongs and still reaches
/// the menu.
struct BouncePlayerFocusedValueKey: FocusedValueKey {
    typealias Value = BouncePlayer
}

extension FocusedValues {
    var bouncePlayer: BouncePlayer? {
        get { self[BouncePlayerFocusedValueKey.self] }
        set { self[BouncePlayerFocusedValueKey.self] = newValue }
    }
}
