import Foundation

/// Kind 7 reactions inside gift wraps (NIP-17 + NIP-25): kept per
/// conversation by the rumor id of the message they are on, and drawn as
/// chips on that bubble (`DMReactionChips`). A reaction is never a message:
/// it adds no bubble, no unread count and no alert.
/// Android twin: service/dm/DMServiceGiftWrap.kt (kind guard, spec §3.2).
extension DMService {
    func receiveReaction(_ opened: NIP17Service.Opened, wrapId: String, in conversationId: String) {
        guard let reaction = MessageReaction(id: opened.rumorId, pubkey: opened.senderPubkey,
                                             content: opened.content, tags: opened.rumorTags,
                                             createdAt: Int64(opened.timestamp.timeIntervalSince1970),
                                             wrapId: wrapId) else { return }
        // A reaction alone never starts a conversation: it waits for one.
        guard let idx = conversations.firstIndex(where: { $0.id == conversationId }) else {
            var parked = parkedReactions[conversationId, default: []]
            guard parked.count < 200, !parked.contains(where: { $0.id == reaction.id }) else { return }
            parked.append(reaction)
            parkedReactions[conversationId] = parked
            return
        }
        var set = conversations[idx].reactions ?? MessageReactionSet()
        guard set.insert(reaction) else { return }
        conversations[idx].reactions = set
        dmUpdateSubject.send()
        saveConversations()
    }

    /// A conversation was just made: the reactions that waited for it go on it.
    func adoptParkedReactions(_ conversationId: String) {
        guard let parked = parkedReactions.removeValue(forKey: conversationId),
              let idx = conversations.firstIndex(where: { $0.id == conversationId }) else { return }
        var set = conversations[idx].reactions ?? MessageReactionSet()
        for reaction in parked { set.insert(reaction) }
        conversations[idx].reactions = set
    }

    /// The chips on a message, from its rumor id.
    func reactionChips(on message: DMMessage, in conversationId: String) -> [ReactionGrouping.Group] {
        guard let rumorId = message.rumorId,
              let set = conversations.first(where: { $0.id == conversationId })?.reactions else { return [] }
        return set.chips(on: rumorId)
    }
}
