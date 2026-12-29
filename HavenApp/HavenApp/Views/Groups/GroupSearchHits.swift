import SwiftUI

/// One group found by the Messages search.
struct GroupSearchHit: Identifiable {
    let entry: GroupList10009.Entry
    /// "Name: matched words" when a message matched; nil when the group's
    /// name did, so the row shows its last message as usual.
    let excerpt: String?
    /// The matched message, which the chat opens at.
    var messageID: String? = nil
    var id: String { GroupInboxSection.tag(entry.ref) }
}

extension GroupService {
    /// The active account's joined groups that match, found by name first,
    /// then by message (GroupSearch). Reads only what is already loaded.
    func searchHits(_ query: String, profiles: [String: FeedProfile]) -> [GroupSearchHit] {
        guard !DMSearch.normalizedQuery(query).isEmpty,
              account == ConfigService.shared.activeAccountHexPubkey else { return [] }
        let gate = FeedService.shared.feedGate
        var named: [GroupSearchHit] = [], said: [GroupSearchHit] = []
        for entry in entries {
            let state = states[entry.ref]
            let match = GroupSearch.match(
                query, name: Self.displayName(entry, state: state), messages: state?.timeline.messages ?? [],
                profileName: { profiles[$0]?.bestName },
                isShown: { m in
                    GroupWebFold.fold(id: m.id, sender: m.senderPubkey, fromMe: m.isFromMe, content: m.content,
                                      replyTo: m.replyTo, in: gate, me: account, revealed: []) == .shown
                })
            switch match {
            case .name: named.append(GroupSearchHit(entry: entry, excerpt: nil))
            case .message(let m, let text):
                let line = memberName(m.senderPubkey, profiles: profiles) + ": " + DMSearch.excerpt(text, query: query)
                said.append(GroupSearchHit(entry: entry, excerpt: line, messageID: m.id))
            case nil: break
            }
        }
        return named + said
    }
}

/// The group rows in the Messages search results: pushed into on iPhone and
/// Mac, or selected into the right pane on iPad.
struct GroupSearchRows: View {
    let hits: [GroupSearchHit]
    @ObservedObject var groups: GroupService
    let selectable: Bool
    @EnvironmentObject var nostrService: NostrService

    var body: some View {
        ForEach(hits) { hit in
            let row = GroupRow(entry: hit.entry, groups: groups,
                               unread: GroupSeenStore.shared.isUnread(hit.entry.ref, account: groups.account, groups: groups),
                               muting: GroupMuteStore.shared.current(hit.entry.ref, account: groups.account),
                               match: hit.excerpt)
            Group {
                if selectable {
                    row.tag(hit.id)
                } else {
                    NavigationLink(destination: GroupChatView(ref: hit.entry.ref, openAt: hit.messageID)
                        .environmentObject(nostrService)) { row }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.platformSecondaryGroupedBackground)
            .listRowSeparator(.hidden)
        }
    }
}
