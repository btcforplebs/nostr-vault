import SwiftUI

// MARK: - Dock Hold Menu Row

/// One row of the open dock hold menu (`DockHoldMenuOverlay`). Its own view,
/// compared on `(entry, hovered)`, so a slide from row to row redraws only
/// the row the finger left and the one it reached.
struct DockHoldMenuRow: View, Equatable {
    let entry: DockHoldEntry
    let hovered: Bool

    var body: some View {
        Button {
            DockHoldMenu.shared.pick(entry.id)
        } label: {
            HStack(spacing: 10) {
                icon
                    .frame(width: 24)
                    .overlay(alignment: .topTrailing) {
                        NewsDot(isShown: entry.hasNews, size: 8)
                            .offset(x: 2, y: -2)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(entry.title)
                        .font(.appSystem(size: 16, weight: entry.isCurrent ? .bold : .medium))
                        .lineLimit(1)
                    if let subtitle = entry.subtitle {
                        Text(subtitle)
                            .font(.appSystem(size: 12))
                            .opacity(0.7)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 16)
                if entry.isCurrent {
                    Image(systemName: "checkmark")
                        .font(.appSystem(size: 13, weight: .bold))
                }
            }
            .foregroundStyle(hovered ? Color.onAccent : (entry.isCurrent ? Color.accentText : Color.primary))
            .padding(.horizontal, 14)
            .frame(width: 210, height: entry.subtitle == nil ? 42 : 50)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(hovered ? Color.havenPurple : Color.clear)
            )
            .scaleEffect(hovered ? Motion.scale(1.04) : 1, anchor: .center)
            .animation(MenuMotion.row(), value: hovered)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(entry.hasNews ? "New activity" : "")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { DockHoldMenu.shared.rowFrames[entry.id] = $0 }
    }

    @ViewBuilder private var icon: some View {
        if let hex = entry.avatarHex {
            AvatarView(url: entry.avatarURL, pubkey: hex, size: 24)
        } else if entry.isRelay {
            GroupPicture(url: entry.avatarURL, size: 24, mark: entry.symbol)
        } else {
            Image(systemName: entry.symbol)
                .font(.appSystem(size: 16, weight: .semibold))
        }
    }
}
