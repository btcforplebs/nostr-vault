import SwiftUI

// MARK: - Post Fan Overlay

/// The open Post fan: each post type a circle on a quarter circle around
/// the Post button, its name just outside it, Note straight above the
/// button. Drawn over the space it is mounted on (the feed), in global
/// coordinates, from the menu's anchor (the button's frame). The finger
/// stays in the button's own drag; the items only report their frames.
struct PostFanOverlay: View {
    @ObservedObject private var menu = PostFanMenu.shared

    var body: some View {
        GeometryReader { geo in
            let space = geo.frame(in: .global)
            let center = CGPoint(x: menu.anchor.midX - space.minX, y: menu.anchor.midY - space.minY)
            let left = PostFanLayout.opensLeft(buttonMidX: menu.anchor.midX, screenMidX: space.midX)
            ZStack(alignment: .topLeading) {
                if menu.isOpen {
                    Color.shade.opacity(0.32)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { menu.close() }
                        .transition(.opacity)

                    PostFanItems(entries: menu.entries, center: center, opensLeft: left)
                        .transition(.scale(scale: 0.2, anchor: UnitPoint(
                            x: geo.size.width > 0 ? center.x / geo.size.width : 1,
                            y: geo.size.height > 0 ? center.y / geo.size.height : 1))
                            .combined(with: .opacity))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(menu.isOpen)
    }
}

/// The fan's items. The only part that watches the hover, so a slide from
/// type to type redraws the items, not the feed under them.
private struct PostFanItems: View {
    let entries: [DockHoldEntry]
    let center: CGPoint
    let opensLeft: Bool
    @ObservedObject private var hover = DockHoldHover.shared

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let at = PostFanLayout.offset(index: index, count: entries.count, opensLeft: opensLeft)
                let labelAt = PostFanLayout.labelOffset(index: index, count: entries.count, opensLeft: opensLeft)
                PostFanItem(entry: entry, hovered: hover.id == entry.id)
                    .position(x: center.x + at.dx, y: center.y + at.dy)
                Text(entry.title)
                    .font(.appSystem(size: 12, weight: hover.id == entry.id ? .bold : .semibold))
                    .foregroundStyle(Color.white)
                    .shadow(color: Color.shade.opacity(0.6), radius: 3)
                    .lineLimit(1)
                    .fixedSize()
                    .position(x: center.x + labelAt.dx, y: center.y + labelAt.dy)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// One type's circle. Reports a hit frame a little wider than the circle,
/// which is as wide as the gap to its neighbours allows.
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
                .shadow(color: Color.shade.opacity(0.3), radius: 10, y: 4)
                .scaleEffect(hovered ? 1.18 : 1)
                .animation(.spring(response: 0.16, dampingFraction: 0.7), value: hovered)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(entry.title)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            PostFanMenu.shared.rowFrames[entry.id] = frame.insetBy(dx: -6, dy: -6)
        }
    }
}
