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
    @ViewBuilder let label: () -> Label

    /// The fan's menu: never the dock's, so the dock overlay stays shut.
    static var menu: DockHoldMenu { PostFanMenu.shared }

    var body: some View {
        DockHoldButton(
            onTap: onTap,
            entries: Self.entries,
            onPick: { id in PostFanKind(rawValue: id).map(onPick) },
            menu: Self.menu,
            label: label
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
        return menu
    }()
}
