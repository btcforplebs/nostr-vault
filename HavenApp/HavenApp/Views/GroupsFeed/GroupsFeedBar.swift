import SwiftUI

/// The Groups feed's controls in the top bar: which relay, and Chats, which
/// goes to that relay's chats (its chats have a Feed button in the same
/// spot). Narrow screens shorten the relay's name before anything drops out.
struct GroupsFeedBar: View {
    @ObservedObject private var store = GroupsFeedStore.shared

    var body: some View {
        if store.page.relay == nil {
            // Never an empty bubble in the bar.
            Button { GroupsFeedSheet.shared.isJoining = true } label: {
                Image(systemName: "plus")
                    .font(.appSystem(size: 16, weight: .semibold))
                    .foregroundColor(.accentText)
                    .frame(width: 44, height: IconFilterButton.minHeight)
                    .padding(.vertical, IconFilterButton.tapSlop)
                    .contentShape(Rectangle())
                    .padding(.vertical, -IconFilterButton.tapSlop)
            }
            .buttonStyle(.plain)
            .help("Join or add a relay")
            .accessibilityLabel("Join or add a relay")
        } else {
            ViewThatFits(in: .horizontal) {
                pill(name: 150, chatsWord: true)
                pill(name: 100, chatsWord: true)
                pill(name: 110, chatsWord: false)
                pill(name: 72, chatsWord: false)
                pill(name: 44, chatsWord: false)
            }
        }
    }

    private func pill(name width: CGFloat, chatsWord: Bool) -> some View {
        HStack(spacing: 0) {
            GroupsFeedRelayChip(nameWidth: width)
            Divider().frame(height: 20)
            GroupsFeedChatsButton(showsWord: chatsWord)
        }
        .fixedSize()
    }
}

/// The relay on screen; a menu of your relays.
struct GroupsFeedRelayChip: View {
    let nameWidth: CGFloat
    @ObservedObject private var store = GroupsFeedStore.shared

    var body: some View {
        if let relay = store.page.relay {
            Menu {
                GroupsFeedRelayMenuItems()
            } label: {
                HStack(spacing: 4) {
                    Text(CleanMode.shown(relay.name))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: nameWidth)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down")
                        .font(.appSystem(size: 10, weight: .semibold))
                }
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.accentText)
                .padding(.horizontal, 10)
                .frame(minHeight: IconFilterButton.minHeight)
                .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuOrder(.fixed)
            .help("Choose the relay")
            .accessibilityLabel(Text("Relay: \(CleanMode.shown(relay.name))"))
            .accessibilityHint(Text("Choose which relay this feed reads"))
            .accessibilityIdentifier("groupsFeed.relay")
        }
    }
}

/// Your relays, then Join.
struct GroupsFeedRelayMenuItems: View {
    @ObservedObject private var store = GroupsFeedStore.shared
    @ObservedObject private var icons = GroupsFeedRelayIcons.shared

    var body: some View {
        Section {
            ForEach(store.page.relays) { relay in
                Toggle(isOn: Binding(get: { relay.url == store.page.relay?.url }, set: { _ in store.open(relay.url) })) {
                    Label {
                        Text(CleanMode.shown(relay.name))
                    } icon: {
                        relay.icon.flatMap { icons.icons[$0] } ?? Image(systemName: "person.3")
                    }
                }
            }
        }
        Section {
            Button { GroupsFeedSheet.shared.isJoining = true } label: { Label("Join or add a relay", systemImage: "plus") }
        }
    }
}

/// The folded bar's menu: the relays, and their chats.
struct GroupsFeedFoldedMenuItems: View {
    @ObservedObject private var store = GroupsFeedStore.shared

    var body: some View {
        if let relay = store.page.relay {
            Section {
                Button { RelayChatsVisit.open(relay: relay.url) } label: {
                    Label("Chats", systemImage: "bubble.left.and.bubble.right")
                }
            }
        }
        GroupsFeedRelayMenuItems()
    }
}

/// To the chats of the relay on screen, with a dot when one has something new.
struct GroupsFeedChatsButton: View {
    let showsWord: Bool
    @ObservedObject private var store = GroupsFeedStore.shared

    var body: some View {
        if let relay = store.page.relay {
            Button { RelayChatsVisit.open(relay: relay.url) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.appSystem(size: 15, weight: .semibold))
                        .overlay(alignment: .topTrailing) {
                            if store.page.hasUnread {
                                Circle().fill(Color.red).frame(width: 8, height: 8).offset(x: 3, y: -3)
                            }
                        }
                    if showsWord {
                        Text("Chats").font(.appSystem(size: 13, weight: .semibold))
                    }
                }
                .foregroundColor(.accentText)
                .padding(.horizontal, 10)
                .frame(minHeight: IconFilterButton.minHeight)
                .padding(.vertical, IconFilterButton.tapSlop)
                .contentShape(Rectangle())
                .padding(.vertical, -IconFilterButton.tapSlop)
            }
            .buttonStyle(.plain)
            .help("Open this relay's chats")
            .accessibilityLabel("Chats")
            .accessibilityValue(store.page.hasUnread ? "New messages" : "")
            .accessibilityHint(Text("Opens the chats of \(CleanMode.shown(relay.name))"))
            .accessibilityIdentifier("groupsFeed.chats")
        }
    }
}

/// What the feed puts up when asked from elsewhere: the join sheet (the bar's
/// menu, the empty feed) and why a post has nowhere to go.
@MainActor
final class GroupsFeedSheet: ObservableObject {
    static let shared = GroupsFeedSheet()
    @Published var isJoining = false
    @Published var refused: GroupsFeedPost?
}
