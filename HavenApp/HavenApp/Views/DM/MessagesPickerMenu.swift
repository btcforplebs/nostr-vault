import SwiftUI

/// The top-left of Messages (Logen 2026-12-03, second pass): a menu with
/// "DM" first, then every joined group by name, then All groups. A red dot
/// marks DM or any group with something unread; picking a group opens it.
/// On iOS a glass pill with the current list's icon, name and a chevron; on
/// the Mac a header row over the list, like the Feed's.
/// Android twin: ui/screens/dm/MessagesTabBar.kt (still the segmented bar).
struct MessagesPickerMenu: View {
    /// One joined group as the menu shows it.
    struct GroupItem: Identifiable {
        let ref: GroupRef
        let name: String
        let unread: Bool
        var id: String { ref.canonicalId }
    }

    @Binding var selection: MessagesTab
    let directUnread: Bool
    let groups: [GroupItem]
    /// Opens a group's chat (pushed, or in the iPad's right pane).
    let openGroup: (GroupRef) -> Void

    private var groupsUnread: Bool { groups.contains(where: \.unread) }

    /// Something waits outside the list you are on.
    private var otherUnread: Bool {
        selection == .direct ? groupsUnread : directUnread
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

    private func pick(_ tab: MessagesTab) {
        withAnimation(Motion.scrollJump) { selection = tab }
    }

    private var menu: some View {
        Menu {
            Button { pick(.direct) } label: {
                item(MessagesTab.direct.title, unread: directUnread,
                     symbol: MessagesTab.direct.symbolName, current: selection == .direct)
            }
            .accessibilityIdentifier("messages.picker.dm")
            if !groups.isEmpty {
                Section {
                    ForEach(groups) { group in
                        Button { openGroup(group.ref) } label: {
                            item(group.name, unread: group.unread, symbol: nil, current: false)
                        }
                    }
                }
            }
            Section {
                Button { pick(.groups) } label: {
                    item(String(localized: "All groups"), unread: false,
                         symbol: MessagesTab.groups.symbolName, current: selection == .groups)
                }
                .accessibilityIdentifier("messages.picker.allGroups")
            }
        } label: {
            label
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        #if os(macOS)
        .menuIndicator(.hidden)
        .help("Switch to DM or a group")
        .fixedSize()
        #endif
        .accessibilityIdentifier("messages.picker")
        .accessibilityLabel(Text("Messages: \(selection.title)"))
        .accessibilityValue(otherUnread ? Text("Unread elsewhere") : Text(""))
        .accessibilityHint(Text("Switch to DM or a group"))
    }

    /// A menu row: the name, "Unread" under it for VoiceOver and the Mac,
    /// and a red dot as its icon when unread (menus drop tints, so the dot
    /// is a drawn image; a checkmark marks the list you are on).
    @ViewBuilder
    private func item(_ name: String, unread: Bool, symbol: String?, current: Bool) -> some View {
        Label {
            Text(name)
            if unread { Text("Unread") }
        } icon: {
            if unread {
                MessagesUnreadDot.menuImage
            } else if current {
                Image(systemName: "checkmark")
            } else if let symbol {
                Image(systemName: symbol)
            } else {
                Image(systemName: "person.2")
            }
        }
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
            if otherUnread {
                unreadDot.padding(.leading, 2)
            }
        }
        .foregroundColor(.primary)
        .contentShape(Rectangle())
        #endif
    }

    @ViewBuilder
    private var unreadDot: some View {
        if otherUnread {
            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        }
    }
}

extension MessagesTab {
    var title: String {
        switch self {
        case .direct: return String(localized: "DM")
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
