import SwiftUI

/// Direct | Groups in the top-left of Messages, the same kind of picker the
/// Feed has for its feeds (Logen 2026-12-03): on iOS a glass pill with the
/// tab's icon, name and a chevron; on the Mac a header row over the list,
/// like the Feed's. A tab with something unread is marked in the menu, and
/// the pill carries a dot while the other tab has something unread.
/// Android twin: ui/screens/dm/MessagesTabBar.kt (still the segmented bar).
struct MessagesPickerMenu: View {
    @Binding var selection: MessagesTab
    let directUnread: Bool
    let groupsUnread: Bool

    private func isUnread(_ tab: MessagesTab) -> Bool {
        tab == .direct ? directUnread : groupsUnread
    }

    /// Something waits on the tab you are not on.
    private var otherTabUnread: Bool {
        MessagesTab.allCases.contains { $0 != selection && isUnread($0) }
    }

    var body: some View {
        #if os(iOS)
        // Not folded: Messages has no scroll-folding bar for it to pair with.
        ChromeMorphCapsule(alignment: .leading, isEnabled: false) { menu }
        #else
        HStack(spacing: 12) {
            menu
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.platformSecondaryGroupedBackground)
        #endif
    }

    private var menu: some View {
        Menu {
            Picker(selection: Binding(
                get: { selection },
                set: { tab in withAnimation(Motion.scrollJump) { selection = tab } }
            )) {
                ForEach(MessagesTab.allCases, id: \.self) { tab in
                    Label {
                        Text(tab.title)
                        if isUnread(tab) { Text("Unread") }
                    } icon: {
                        Image(systemName: tab.symbolName)
                    }
                    .tag(tab)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            label
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        #if os(macOS)
        .menuIndicator(.hidden)
        .help("Switch between Direct and Groups")
        .fixedSize()
        #endif
        .accessibilityIdentifier("messages.picker")
        .accessibilityLabel(Text("Messages: \(selection.title)"))
        .accessibilityValue(otherTabUnread ? Text("Unread in the other tab") : Text(""))
        .accessibilityHint(Text("Switch between Direct and Groups"))
    }

    @ViewBuilder
    private var label: some View {
        #if os(iOS)
        HStack(spacing: 0) {
            Image(systemName: selection.symbolName)
                .font(.appSystem(size: 15, weight: .semibold))
                .foregroundColor(.ink)
                .frame(width: 30, height: 30)
                .overlay(alignment: .topTrailing) { unreadDot }
            HStack(spacing: 3) {
                Text(selection.title)
                    .font(.appSystem(size: 17, weight: .bold))
                Image(systemName: "chevron.down")
                    .font(.appSystem(size: 9, weight: .bold))
            }
            .foregroundColor(.ink)
            .padding(.leading, 8)
            .padding(.trailing, 12)
        }
        .padding(.leading, 7)
        .padding(.vertical, 7)
        // The toolbar proposes a narrow width; keep the name from truncating.
        .fixedSize()
        .contentShape(Rectangle())
        #else
        HStack(spacing: 4) {
            Text(selection.title)
                .font(.appSystem(size: 13, weight: .semibold))
            Image(systemName: "chevron.down")
                .font(.appSystem(size: 9, weight: .bold))
            if otherTabUnread {
                unreadDot.padding(.leading, 2)
            }
        }
        .foregroundColor(.primary)
        .contentShape(Rectangle())
        #endif
    }

    @ViewBuilder
    private var unreadDot: some View {
        if otherTabUnread {
            Circle()
                .fill(Color.havenPurple)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
    }
}

extension MessagesTab {
    var title: String {
        switch self {
        case .direct: return String(localized: "Direct")
        case .groups: return String(localized: "Groups")
        }
    }

    var symbolName: String {
        switch self {
        case .direct: return "bubble.left.and.bubble.right"
        case .groups: return "person.2"
        }
    }
}

#if os(iOS)
extension View {
    /// The picker names the list, as the Feed's does, so the bar shows no
    /// centred title next to it (it stays set for Back and VoiceOver).
    @ViewBuilder
    func hidingMessagesBarTitle() -> some View {
        if #available(iOS 18.0, *) {
            self.toolbar(removing: .title)
        } else {
            self
        }
    }
}
#endif
