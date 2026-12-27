import AVKit
import Combine
import SwiftUI

// MARK: - Floating button row

/// Shares the row above the iPhone tab bar between the mini player and the
/// screen's floating button (Post, Blossom, Relay). Each floating button
/// reports its width here; the mini player stops short of it, with a gap,
/// and the button always sits level with where the mini player goes, so the
/// mini player closing never moves it (Logen, 2026-10-05).
@MainActor
final class FloatingButtonRow: ObservableObject {
    static let shared = FloatingButtonRow()
    static let buttonHeight: CGFloat = 48
    /// Where a floating button sits before the tab bar has been measured.
    static let defaultBottom: CGFloat = 90
    static let trailingInset: CGFloat = 20
    static let gap: CGFloat = 10

    /// Space the mini player leaves on its right: the visible button's
    /// width, its trailing inset and the gap. Zero when no button is showing.
    @Published private(set) var reservedWidth: CGFloat = 0
    /// Bottom padding for floating buttons, from the bottom safe area:
    /// level with the mini player's spot, whether or not it's showing.
    @Published private(set) var buttonBottom: CGFloat = defaultBottom
    /// Extra room under floating buttons while the return pill sits in
    /// their row (`ReturnPillLayer`); 0 otherwise.
    @Published private(set) var lift: CGFloat = 0
    /// The tab bar and the mini player above it, together; 0 where there is
    /// no iPhone tab bar. The return pill sits on top of this.
    @Published private(set) var chromeHeight: CGFloat = 0
    /// The part of the dock already inside the screens' bottom safe area
    /// (the root's band, for picture-in-picture; `DockClearance`). Anything
    /// placed from that edge takes it off, or it sits a whole dock too high.
    @Published private(set) var band: CGFloat = 0

    /// The keyboard, when it is for a text box on the page itself. The dock
    /// reads it here too, so dock and buttons change in one move.
    @Published private(set) var keyboard = PageKeyboard()

    private var widths: [UUID: CGFloat] = [:]
    /// The dock as measured, whether or not the keyboard hides it.
    private var dockHeight: CGFloat = 0
    #if os(iOS)
    private var keyboardWatch: PageKeyboardWatch?
    /// Any keyboard, on the page or in a sheet (`NoLeftoverKeyboardSpace`).
    let anyKeyboard = AnyKeyboard()
    #endif

    init() {
        #if os(iOS)
        keyboardWatch = PageKeyboardWatch { [weak self] move, shows, onPage in
            self?.anyKeyboard.moves(move, shows: shows)
            self?.keyboardMoves(move, shows: shows, onPage: onPage)
        }
        #endif
    }

    /// What is left of `height` (the dock, or part of it) to clear by hand.
    func clearing(_ height: CGFloat) -> CGFloat {
        DockClearance.remaining(height, band: band)
    }

    func report(_ id: UUID, width: CGFloat?) {
        widths[id] = width
        let widest = widths.values.max() ?? 0
        reservedWidth = widest > 0 ? widest + Self.trailingInset + Self.gap : 0
    }

    func update(tabBarOnlyHeight: CGFloat) {
        // The mini player sits 6pt above the tab bar (the inset's spacing).
        buttonBottom = tabBarOnlyHeight > 0
            ? tabBarOnlyHeight + 6
            : Self.defaultBottom
    }

    func update(chromeHeight: CGFloat) {
        dockHeight = chromeHeight
        updateDock()
    }

    /// The keyboard opens or closes: everything that makes way for it does so
    /// on the keyboard's own timing. One in a sheet changes nothing here.
    func keyboardMoves(_ move: KeyboardMove, shows: Bool, onPage: Bool) {
        var next = keyboard
        if shows { next.willShow(onPage: onPage, height: move.height) } else { next.willHide() }
        guard next != keyboard else { return }
        withAnimation(move.animation) {
            keyboard = next
            updateDock()
        }
    }

    private func updateDock() {
        // Typing, there is no dock to clear.
        let chromeHeight = keyboard.isUp ? 0 : dockHeight
        if self.chromeHeight != chromeHeight { self.chromeHeight = chromeHeight }
        let band = DockClearance.band(dockHeight: chromeHeight, keyboardUp: keyboard.isUp)
        if self.band != band { self.band = band }
    }

    func setLift(_ lift: CGFloat) {
        if self.lift != lift { self.lift = lift }
    }
}

/// Places a floating button (Post, Blossom, Relay) in the row above the tab
/// bar and reports its width so the mini player can make room for it.
///
/// Where there is no iPhone tab bar (the iPad split, macOS) there's no row to
/// share: the button sits at the ordinary 20pt margin and reports nothing.
struct FloatingButtonSlot: ViewModifier {
    @ObservedObject private var row = FloatingButtonRow.shared
    @Environment(\.floatingTabBarHeight) private var tabBarHeight
    @State private var id = UUID()

    func body(content: Content) -> some View {
        let sharesRow = tabBarHeight > 0
        content
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { if sharesRow { row.report(id, width: geo.size.width) } }
                        .onChange(of: geo.size.width) { _, width in if sharesRow { row.report(id, width: width) } }
                }
            )
            .onDisappear { row.report(id, width: nil) }
            .padding(.trailing, FloatingButtonRow.trailingInset)
            // From the safe area's bottom, which already holds the dock's
            // band; level with the mini player either way.
            .padding(.bottom, sharesRow ? row.buttonBottom + row.lift - row.band : 20)
            // The engine's spring, as the bars and the return pill.
            .animation(Motion.tapOpen, value: row.buttonBottom)
            .animation(Motion.tapOpen, value: row.lift)
    }
}

/// Keeps a floating button where it is while a keyboard is up for something
/// other than the page: SwiftUI moves everything on the page clear of any
/// keyboard, an alert's or a sheet's too. It fills the page, so its bottom is
/// the one the keyboard pushes; touches beside the button go through.
struct OffOtherKeyboards: ViewModifier {
    var isOn = true
    /// The corner the button is in: the layer fills the page, so it says where.
    var alignment: Alignment = .bottomTrailing

    func body(content: Content) -> some View {
        #if os(iOS)
        if isOn { Layer(content: content, alignment: alignment) } else { content }
        #else
        content
        #endif
    }

    #if os(iOS)
    private struct Layer: View {
        let content: Content
        let alignment: Alignment
        @ObservedObject private var row = FloatingButtonRow.shared

        var body: some View {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                .ignoresSafeArea(.keyboard, edges: row.keyboard.isUp ? [] : .bottom)
        }
    }
    #endif
}

#if os(iOS)
/// Whether a keyboard is up at all. Its own object, so only the chats, not
/// everything beside the dock, redraw for a keyboard in a sheet.
@MainActor
final class AnyKeyboard: ObservableObject {
    @Published private(set) var isUp = false

    func moves(_ move: KeyboardMove, shows: Bool) {
        // Shown with no height is a closed one (`PageKeyboard.willShow`).
        let up = shows && move.height > 0
        guard up != isUp else { return }
        withAnimation(move.animation) { isUp = up }
    }
}
#endif

/// Drops the room iOS still leaves for a keyboard that is gone. Close one with
/// the iPad upright, turn it on its side and come back to a chat from another
/// tab: its message box sat a keyboard's height above the bottom.
struct NoLeftoverKeyboardSpace: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        Layer(content: content)
        #else
        content
        #endif
    }

    #if os(iOS)
    private struct Layer: View {
        let content: Content
        @ObservedObject private var keyboard = FloatingButtonRow.shared.anyKeyboard

        var body: some View {
            content.ignoresSafeArea(.keyboard, edges: keyboard.isUp ? [] : .bottom)
        }
    }
    #endif
}

/// Docks the mini player at the bottom of a screen when no iPhone tab bar
/// is carrying it (`floatingTabBarHeight` is 0 on iPad and Mac).
struct MiniPlayerInset: ViewModifier {
    @Environment(\.floatingTabBarHeight) private var tabBarHeight

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if tabBarHeight == 0 {
                MiniPlayerBar().padding(.bottom, 10)
            }
        }
    }
}
