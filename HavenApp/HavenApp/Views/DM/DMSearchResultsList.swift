import SwiftUI

/// One conversation found by the Messages search.
struct DMSearchHit: Identifiable {
    let conversation: DMConversation
    /// From Requests (outside your Web of Trust) rather than the inbox.
    let isRequest: Bool
    /// The matched words when the hit is in the message text; nil when the
    /// name matched, so the row shows the latest message as usual.
    let excerpt: String?
    /// The matched message, which the chat opens at.
    var messageID: String? = nil
    var id: String { conversation.id }
}

enum DMSearchHits {
    /// Inbox hits first, then Requests, each in the lists' own order. Only
    /// reads conversations already decrypted on this device (DMSearch).
    @MainActor
    static func find(_ query: String, inbox: [DMConversation], requests: [DMConversation],
                     profiles: [String: FeedProfile]) -> [DMSearchHit] {
        guard !DMSearch.normalizedQuery(query).isEmpty else { return [] }
        func hits(_ list: [DMConversation], isRequest: Bool) -> [DMSearchHit] {
            list.compactMap { conversation in
                // A group chat is found by any member's name.
                let people = DMRoom.members(conversation.id).compactMap { profiles[$0] }
                if DMSearch.nameMatches(query, names: people.flatMap { [$0.displayName, $0.name, $0.nip05] }) {
                    return DMSearchHit(conversation: conversation, isRequest: isRequest, excerpt: nil)
                }
                let texts = conversation.messages.map { MessageLinks.readable(DMFile.displayText($0.content), names: MessageMentions.known(in: $0.content, profiles: profiles)) } // never search or show a locked photo's key
                guard let i = DMSearch.newestTextMatch(query, texts: texts) else { return nil }
                return DMSearchHit(conversation: conversation, isRequest: isRequest,
                                   excerpt: DMSearch.excerpt(texts[i], query: query),
                                   messageID: conversation.messages[i].id)
            }
        }
        return hits(inbox, isRequest: false) + hits(requests, isRequest: true)
    }
}

extension DMSearchHits {
    /// The message a chat picked from the results in the iPad's two panes
    /// opens at; nil without a search, or when the name matched.
    @MainActor
    static func openAt(_ id: String, query: String, profiles: [String: FeedProfile]) -> String? {
        guard !DMSearch.normalizedQuery(query).isEmpty else { return nil }
        if id.hasPrefix("group:") {
            return GroupService.shared.searchHits(query, profiles: profiles).first { $0.id == id }?.messageID
        }
        let picked = DMService.shared.conversations.filter { $0.id == id }
        return find(query, inbox: picked, requests: [], profiles: profiles).first?.messageID
    }
}

/// What Messages shows while a search is typed: the matching conversations,
/// the account's matching groups (GroupSearchRows), then Requests,
/// pushed into on iPhone/Mac, or selected into the right pane on iPad.
struct DMSearchResultsList: View {
    @EnvironmentObject var nostrService: NostrService
    @EnvironmentObject var configService: ConfigService
    let hits: [DMSearchHit]
    let query: String
    @ObservedObject private var groups = GroupService.shared
    /// The iPad two-pane inbox's selection; nil pushes the thread instead.
    var selection: Binding<String?>? = nil

    var body: some View {
        let groupHits = groups.searchHits(query, profiles: nostrService.profiles)
        let inbox = hits.filter { !$0.isRequest }, requests = hits.filter(\.isRequest)
        Group {
            if hits.isEmpty && groupHits.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if let selection {
                List(selection: selection) {
                    ForEach(inbox) { row($0).tag($0.id) }
                    GroupSearchRows(hits: groupHits, groups: groups, selectable: true)
                    ForEach(requests) { row($0).tag($0.id) }
                }
            } else {
                List {
                    ForEach(inbox) { link($0) }
                    GroupSearchRows(hits: groupHits, groups: groups, selectable: false)
                    ForEach(requests) { link($0) }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.platformWindowBackground.ignoresSafeArea())
    }

    private func latest(_ hit: DMSearchHit) -> String {
        let last = hit.conversation.lastMessage
        return MessagePreview.text(last?.content ?? "", replyTo: last?.replyTo, profiles: nostrService.profiles)
    }

    private func link(_ hit: DMSearchHit) -> some View {
        NavigationLink(destination: DMThreadView(counterpartyPubkey: hit.id, openAt: hit.messageID)
            .environmentObject(nostrService)
            .environmentObject(configService)) {
            row(hit)
        }
        .listRowBackground(Color.platformSecondaryGroupedBackground)
    }

    private func row(_ hit: DMSearchHit) -> some View {
        // A Requests hit says so, ahead of the matched words or the latest message.
        let text = hit.excerpt ?? (hit.isRequest ? String(latest(hit).prefix(60)) : nil)
        let preview = hit.isRequest ? "Request · " + (text ?? "") : text
        return ConversationRow(conversation: hit.conversation, nostrService: nostrService, preview: preview,
                               loadPicture: !hit.isRequest)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowSeparator(.hidden)
    }
}
