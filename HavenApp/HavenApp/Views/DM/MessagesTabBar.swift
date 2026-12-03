import SwiftUI

/// Direct | Groups at the top of Messages (Logen 2026-12-03). A tab with
/// something unread carries a dot. Android twin: ui/screens/dm/MessagesTabBar.kt.
struct MessagesTabBar: View {
    @Binding var selection: MessagesTab
    let directUnread: Bool
    let groupsUnread: Bool
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 4) {
            tab(.direct, title: "Direct", unread: directUnread)
            tab(.groups, title: "Groups", unread: groupsUnread)
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .frame(maxWidth: 420)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Color.platformWindowBackground)
    }

    private func tab(_ value: MessagesTab, title: LocalizedStringKey, unread: Bool) -> some View {
        let selected = selection == value
        return Button {
            withAnimation(Motion.scrollJump) { selection = value }
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.appSystem(size: 14, weight: selected ? .semibold : .medium))
                    .foregroundColor(selected ? .primary : .secondary)
                if unread {
                    Circle()
                        .fill(Color.havenPurple)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.platformSecondaryGroupedBackground)
                        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(unread ? Text("Unread") : Text(""))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
