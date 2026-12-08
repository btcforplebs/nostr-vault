import SwiftUI

// MARK: - Post Fan Button

/// The feed's Post button with the post-type fan (Logen 2026-12-04): hold
/// it, or slide up from it, and the types fan out on a quarter circle
/// (`PostFanOverlay`); slide onto one and let go to open that composer.
/// A plain tap still runs `onTap`, the composer the feed already picks.
///
/// Built on `DockHoldButton` with its own `DockHoldMenu`, so the dock's
/// timings, haptics and tap grace are the same here.
struct PostFanButton<Label: View>: View {
    let accessibilityLabel: String
    let onTap: () -> Void
    let onPick: (PostFanKind) -> Void
    /// The button's face, told whether the fan is open (so its glyph can
    /// turn from + to ×, `PostFanGlyph`).
    @ViewBuilder let label: (Bool) -> Label
    @ObservedObject private var fan = PostFanMenu.shared

    init(accessibilityLabel: String, onTap: @escaping () -> Void, onPick: @escaping (PostFanKind) -> Void,
         @ViewBuilder label: @escaping (Bool) -> Label) {
        self.accessibilityLabel = accessibilityLabel
        self.onTap = onTap
        self.onPick = onPick
        self.label = label
    }

    /// The fan's menu: never the dock's, so the dock overlay stays shut.
    static var menu: DockHoldMenu { PostFanMenu.shared }

    var body: some View {
        DockHoldButton(
            onTap: onTap,
            entries: Self.entries,
            onPick: { id in PostFanKind(rawValue: id).map(onPick) },
            menu: Self.menu,
            openHapticStyle: .soft,
            label: { label(fan.isOpen) }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onTap)
        .accessibilityActions {
            ForEach(PostFanKind.allCases) { kind in
                Button(kind.accessibilityLabel) { onPick(kind) }
            }
        }
    }

    static func entries() -> [DockHoldEntry] {
        PostFanKind.allCases.map { DockHoldEntry(id: $0.rawValue, title: $0.title, symbol: $0.symbol) }
    }
}

/// The one menu instance behind every Post fan.
@MainActor
enum PostFanMenu {
    static let shared: DockHoldMenu = {
        let menu = DockHoldMenu()
        menu.sideSlop = 0
        // Picked by the slide's direction past a short dead zone, not by
        // reaching a circle (Logen 2026-12-08): a quick flick picks.
        menu.directionalPick = { [unowned menu] slide in
            let entries = menu.entries
            let left = PostFanLayout.opensLeft(buttonMidX: menu.anchor.midX, screenMidX: space.midX)
            return PostFanLayout.index(toward: slide, count: entries.count, opensLeft: left).map { entries[$0].id }
        }
        return menu
    }()

    /// The space the fan is drawn over (the feed), global coordinates, as
    /// `PostFanOverlay` last measured it: which way the fan opens.
    static var space: CGRect = UIScreen.main.bounds
}

/// The Post button's glyph: its own symbol while shut; a + that turns into
/// a × while the fan is open, and back. Reduce Motion: a plain crossfade.
struct PostFanGlyph: View {
    let symbol: String
    let open: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Image(systemName: symbol)
                .opacity(open ? 0 : 1)
            Image(systemName: "plus")
                .rotationEffect(.degrees(open || reduceMotion ? 45 : 0))
                .opacity(open ? 1 : 0)
        }
        .animation(reduceMotion ? .easeInOut(duration: PostFanLayout.dimFade)
                                : .spring(response: 0.26, dampingFraction: 0.82), value: open)
    }
}
