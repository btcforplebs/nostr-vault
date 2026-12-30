import SwiftUI

/// One relay's chats: yours, newest activity first, requests still waiting,
/// then the others the relay lists, to join from here. Yours come ready from
/// `MessagesRelays`, so they are there at once; the others are asked for only
/// while this is open, without signing in (`RelayPageReader`).
struct RelayChatsList: View {
    let relay: String
    /// Marks the open chat, beside this list on an iPad.
    var selected: GroupRef?
    let onOpen: (GroupRef) -> Void
    @StateObject private var reader: RelayPageReader
    @ObservedObject private var relays = MessagesRelays.shared
    private let groups = GroupService.shared

    init(relay: String, selected: GroupRef? = nil, onOpen: @escaping (GroupRef) -> Void) {
        self.relay = relay
        self.selected = selected
        self.onOpen = onOpen
        _reader = StateObject(wrappedValue: RelayPageReader(relayURL: relay, groupsOnly: true))
    }

    var body: some View {
        let row = relays.relay(relay)
        let mine = row?.chats ?? []
        let requests = (row?.requested ?? []).compactMap { ref in groups.requested.first { $0.ref == ref } }
        let known = Set(mine.map(\.ref) + requests.map(\.ref))
        let others = reader.groups.filter { !known.contains($0.ref) }
        List {
            ForEach(mine) { chat in
                Button { onOpen(chat.ref) } label: {
                    GroupRow(chat: chat) { GroupPreviewInbox.shared.open(GroupLink(ref: chat.ref), fromList: true) }
                }
                .buttonStyle(ChatRowButtonStyle(selected: chat.ref == selected))
                .contextMenu {
                    Section("Notifications") {
                        GroupMuteMenuItems(ref: chat.ref, account: groups.account)
                    }
                }
                .chatRow()
            }
            ForEach(requests, id: \.ref) { request in
                GroupRequestedRow(request: request, groups: groups)
                    .padding(.horizontal, 16)
                    .chatRow()
            }
            if !others.isEmpty {
                Text(known.isEmpty ? "Chats here" : "More chats here")
                    .font(.appSystem(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                    .padding(.top, known.isEmpty ? 4 : 20)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .chatRow(background: .clear)
                ForEach(others) { group in
                    RelayOtherChatRow(group: group, onJoined: onOpen)
                        .chatRow()
                }
            } else if known.isEmpty {
                waiting
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 48)
                    .chatRow(background: .clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.platformWindowBackground.ignoresSafeArea())
        .onAppear { reader.start() }
        .onDisappear { reader.stop() }
    }

    /// A relay you have no chat on yet.
    @ViewBuilder
    private var waiting: some View {
        if reader.unreachable {
            note("Couldn't reach this relay.")
        } else if reader.listed {
            note("This relay doesn't list any groups.")
        } else {
            ProgressView()
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.appSystem(size: 14))
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
    }
}

extension View {
    /// A chat's row in Messages: edge to edge, its own padding inside, no lines.
    func chatRow(background: Color? = nil) -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(background ?? .platformSecondaryGroupedBackground)
            .listRowSeparator(.hidden)
    }
}

/// A chat's row as a button: it darkens under the finger, and stays marked
/// while its chat is open beside the list.
struct ChatRowButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.havenPurple.opacity(0.18) : configuration.isPressed ? Color.primary.opacity(0.08) : .clear)
            .contentShape(Rectangle())
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
