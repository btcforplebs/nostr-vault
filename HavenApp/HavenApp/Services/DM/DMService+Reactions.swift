import Foundation

/// Kind 7 reactions inside gift wraps (NIP-17 + NIP-25): kept per
/// conversation by the rumor id of the message they are on, and drawn as
/// chips on that bubble (`MessageReactionChips`). A reaction is never a
/// message: it adds no bubble, no unread count and no alert. A kind 5 from
/// its author takes it back. Sending: DMService+ReactionSending.
/// Android twin: service/dm/DMServiceGiftWrap.kt (kind guard, spec §3.2).
extension DMService {
    func receiveReaction(_ opened: NIP17Service.Opened, wrapId: String, in conversationId: String) {
        guard let reaction = MessageReaction(id: opened.rumorId, pubkey: opened.senderPubkey,
                                             content: opened.content, tags: opened.rumorTags,
                                             createdAt: Int64(opened.timestamp.timeIntervalSince1970),
                                             wrapId: wrapId) else { return }
        updateReactions(in: conversationId) { $0.insert(reaction) }
        // The same reaction in another wrap: the set keeps only the first
        // one's id, so remember this one or every launch opens it again.
        if let set = conversations.first(where: { $0.id == conversationId })?.reactions, !set.wrapIds.contains(wrapId) {
            rememberUnreadableGiftWrap(wrapId)
        }
    }

    func receiveReactionDelete(_ opened: NIP17Service.Opened, wrapId: String, in conversationId: String) {
        let ids = opened.rumorTags.filter { $0.count >= 2 && $0[0] == "e" }.map { $0[1] }
        guard !ids.isEmpty else { return }
        let at = Int64(opened.timestamp.timeIntervalSince1970)
        updateReactions(in: conversationId) { $0.delete(ids, by: opened.senderPubkey, wrapId: wrapId, at: at) }
    }

    /// Changes a conversation's reactions, and saves and redraws when that
    /// changed what shows. With no conversation yet (wraps open newest
    /// first, so a reaction or its delete can come before any message),
    /// the change waits in memory and joins the conversation when it is made.
    func updateReactions(in conversationId: String, _ change: (inout MessageReactionSet) -> Bool) {
        guard let idx = conversations.firstIndex(where: { $0.id == conversationId }) else {
            guard parkedReactions[conversationId] != nil || parkedReactions.count < 100 else { return }
            var parked = parkedReactions[conversationId] ?? MessageReactionSet()
            _ = change(&parked)
            parkedReactions[conversationId] = parked
            return
        }
        var set = conversations[idx].reactions ?? MessageReactionSet()
        let shown = change(&set)
        guard set != conversations[idx].reactions else { return }
        conversations[idx].reactions = set
        if shown { dmUpdateSubject.send() }
        saveConversations()
    }

    /// A conversation was just made: the reactions that waited for it go on it.
    func adoptParkedReactions(_ conversationId: String) {
        guard let parked = parkedReactions.removeValue(forKey: conversationId),
              let idx = conversations.firstIndex(where: { $0.id == conversationId }),
              conversations[idx].reactions == nil else { return }
        conversations[idx].reactions = parked
    }

    /// Your own reactions on a message (what Remove offers).
    func myReactions(on message: DMMessage, in conversationId: String) -> [MessageReaction] {
        guard let rumorId = message.rumorId,
              let set = conversations.first(where: { $0.id == conversationId })?.reactions else { return [] }
        return set.mine(on: rumorId, me: loadedAccountPubkey)
    }

    /// The chips on a message, from its rumor id.
    func reactionChips(on message: DMMessage, in conversationId: String) -> [ReactionGrouping.Group] {
        guard let rumorId = message.rumorId,
              let set = conversations.first(where: { $0.id == conversationId })?.reactions else { return [] }
        return set.chips(on: rumorId)
    }
}
