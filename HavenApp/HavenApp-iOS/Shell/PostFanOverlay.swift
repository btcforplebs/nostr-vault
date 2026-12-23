import SwiftUI

// MARK: - Post Fan Overlay

/// The open Post fan: each post type a circle on a quarter circle around
/// the Post button, its name just outside it, Note straight above the
/// button. Drawn over the space it is mounted on (the feed), in global
/// coordinates, from the menu's anchor (the button's frame). The finger
/// stays in the button's own drag; the fan picks by the slide's direction.
///
/// Always mounted, driven by `isOpen` with its own animations
/// (Logen 2026-12-08): the dim fades in as the kinds bloom out of the
/// button one after another, and fades out as they fold back in reverse.
/// Nothing is inserted or removed, so a fast flick can only ever land on
/// fully open or fully shut, never stuck dimmed or half open.
struct PostFanOverlay: View {
    @ObservedObject private var menu = PostFanMenu.shared

    var body: some View {
        GeometryReader { geo in
            let space = geo.frame(in: .global)
            let center = CGPoint(x: menu.anchor.midX - space.minX, y: menu.anchor.midY - space.minY)
            let left = PostFanLayout.opensLeft(buttonMidX: menu.anchor.midX, screenMidX: space.midX)
            ZStack(alignment: .topLeading) {
                Color.shade.opacity(menu.isOpen ? 0.32 : 0)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { menu.close() }
                    .animation(Motion.fade, value: menu.isOpen)

                PostFanItems(entries: menu.entries, center: center, size: geo.size, opensLeft: left, open: menu.isOpen,
                             turnedMidMove: menu.turnedMidMove)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { PostFanMenu.space = $0 }
        }
        .ignoresSafeArea()
        .allowsHitTesting(menu.isOpen)
        .accessibilityHidden(!menu.isOpen)
    }
}

/// The fan's items. The only part that watches the hover, so a slide from
/// type to type redraws the items, not the feed under them.
private struct PostFanItems: View {
    let entries: [DockHoldEntry]
    let center: CGPoint
    /// The overlay's size: each kind grows out of, and folds back into,
    /// the button's middle as a point of it.
    let size: CGSize
    let opensLeft: Bool
    let open: Bool
    /// Opened or closed while the last bloom or fold still ran.
    let turnedMidMove: Bool
    @ObservedObject private var hover = DockHoldHover.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let at = PostFanLayout.offset(index: index, count: entries.count, opensLeft: opensLeft)
                let labelAt = PostFanLayout.labelOffset(index: index, count: entries.count, opensLeft: opensLeft)
                let lit = open && hover.id == entry.id
                Group {
                    PostFanItem(entry: entry, hovered: lit)
                        .position(x: center.x + at.dx, y: center.y + at.dy)
                    Text(entry.title)
                        .font(.appSystem(size: 12, weight: lit ? .bold : .semibold))
                        .foregroundStyle(Color.white)
                        .shadow(color: Color.shade.opacity(0.6), radius: 3)
                        .lineLimit(1)
                        .fixedSize()
                        .offset(y: lit && !reduceMotion ? -PostFanLayout.hoverLift : 0)
                        .animation(Motion.control, value: lit)
                        .position(x: center.x + labelAt.dx, y: center.y + labelAt.dy)
                        .allowsHitTesting(false)
                }
                // Out of the button, small and see-through, then back into it:
                // scaled about the button's middle, so shrinking also pulls
                // the kind in toward the button.
                .scaleEffect(open || reduceMotion ? 1 : PostFanLayout.bloomFrom, anchor: buttonPoint)
                .opacity(open ? 1 : 0)
                .animation(motion(index: index), value: open)
            }
        }
    }

    private var buttonPoint: UnitPoint {
        UnitPoint(x: size.width > 0 ? center.x / size.width : 1,
                  y: size.height > 0 ? center.y / size.height : 1)
    }

    /// One kind's open or fold: the engine's spring, staggered, Note first
    /// out and last in. Turned round in the middle, all of them turn at once;
    /// Reduce Motion is a plain fade, also all at once.
    private func motion(index: Int) -> Animation {
        let move = ShellMotion.open(reduced: reduceMotion)
        if reduceMotion || turnedMidMove { return move }
        return move.delay(open ? PostFanLayout.openDelay(index: index)
                               : PostFanLayout.closeDelay(index: index, count: entries.count))
    }
}

/// One type's circle. Lit: filled, a touch larger and lifted. It still
/// reports its frame, for a tap on it while the fan is open.
private struct PostFanItem: View, Equatable {
    let entry: DockHoldEntry
    let hovered: Bool

    var body: some View {
        Button {
            PostFanMenu.shared.pick(entry.id)
        } label: {
            Image(systemName: entry.symbol)
                .font(.appSystem(size: 19, weight: .semibold))
                .foregroundStyle(hovered ? Color.onAccent : Color.accentText)
                .frame(width: PostFanLayout.itemSide, height: PostFanLayout.itemSide)
                .background {
                    if hovered {
                        Circle().fill(LinearGradient(colors: [Color.havenPurple, Color.havenPurpleLight],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .applyGlassRect(cornerRadius: PostFanLayout.itemSide / 2)
                .shadow(color: Color.shade.opacity(hovered ? 0.4 : 0.3), radius: hovered ? 14 : 10, y: hovered ? 8 : 4)
                .scaleEffect(hovered ? Motion.scale(1.1) : 1)
                .offset(y: hovered && !Motion.isReduced ? -PostFanLayout.hoverLift : 0)
                .animation(Motion.control, value: hovered)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.title)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            PostFanMenu.shared.rowFrames[entry.id] = frame.insetBy(dx: -6, dy: -6)
        }
    }
}
