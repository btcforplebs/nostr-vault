import Foundation

/// Sending a reaction to a DM, and taking it back (spec §3.4).
///
/// A reaction is a kind 7 rumor: content = the emoji (or `:shortcode:` with
/// its NIP-30 tag), `e` = the message's rumor id, `k` = its kind, and the
/// same `p` set as the room, so every member files it under the same
/// conversation. Sealed and gift-wrapped to each member and to yourself,
/// exactly like a message. Taking it back is a kind 5 rumor naming the
/// reaction's rumor id, sent the same way. Some clients ignore a kind 5
/// inside a gift wrap; ours drop the reaction.
///
/// Not a message: no bubble, no Sending… line. It shows at once and goes
/// out in the background; a failure to sign is thrown to the caller.
extension DMService {
    /// Reacts to `message` in `conversationId` with `pick`.
    func sendReaction(_ pick: ReactionPick, to message: DMMessage, in conversationId: String) async throws {
        guard let target = message.rumorId else { return }
        let custom = pick.custom
        let content = custom?.content ?? pick.content
        var tags = [["e", target], ["k", DMFile.parseLink(message.content) != nil ? "15" : "14"]]
        if let custom { tags += CustomEmoji.reactionTags(content: content, emojiTag: custom.tag) }
        try await sendReactionRumor(kind: 7, content: content, tags: tags, in: conversationId)
    }

    /// Takes back your own reaction `reactionId` in `conversationId`.
    func removeReaction(_ reactionId: String, in conversationId: String) async throws {
        try await sendReactionRumor(kind: 5, content: "", tags: [["e", reactionId], ["k", "7"]], in: conversationId)
    }

    private func sendReactionRumor(kind: Int, content: String, tags: [[String]], in conversationId: String) async throws {
        let me = loadedAccountPubkey
        guard !me.isEmpty else { throw Self.roomError("No active account loaded") }
        // The same member cap as a message (sendRoomDM): one wrap per member.
        guard let members = DMRoom.sendMembers(conversationId, me: me) else {
            throw Self.roomError("This chat's members can't be read, or there are more than \(DMRoom.maxMembers).")
        }
        let generation = switchGeneration
        let isNIP46 = ConfigService.shared.config.activeSigningMode() == "nip46"
        let senderPrivkey: String? = isNIP46 ? nil : try await activePrivateKey()
        let pTags = members.map { ["p", $0] }
        let stamp = Int64(Date().timeIntervalSince1970)
        let rumorId = try NIP17Service.rumorID(pubkey: me, createdAt: stamp, kind: kind, tags: pTags + tags, content: content)
        func wrap(to recipient: String) async throws -> NostrEvent {
            try await NIP17Service.createGiftWrapAsync(
                content: content, rumorPTags: pTags, giftWrapRecipient: recipient,
                senderHexPrivkey: senderPrivkey, senderHexPubkey: me,
                rumorKind: kind, fileTags: tags, rumorTimestamp: stamp)
        }
        var wraps: [String: NostrEvent] = [:]
        for member in members { wraps[member] = try await wrap(to: member) }
        let selfWrap = try await wrap(to: me)
        guard switchGeneration == generation else { throw Self.roomError("The account changed before the reaction was sent") }

        // Shown now; its own copy coming back is the same rumor id, so it is not doubled.
        if kind == 7 {
            if let reaction = MessageReaction(id: rumorId, pubkey: me, content: content, tags: pTags + tags,
                                              createdAt: stamp, wrapId: selfWrap.id) {
                updateReactions(in: conversationId) { $0.insert(reaction) }
            }
        } else {
            let ids = tags.filter { $0.first == "e" }.map { $0[1] }
            updateReactions(in: conversationId) { $0.delete(ids, by: me, wrapId: selfWrap.id, at: stamp) }
        }
        seenGiftWrapIds.insert(selfWrap.id)

        let ownRelays = ownDMInboxRelays()
        Task { [weak self] in
            guard let self else { return }
            // One relay-list call for every member, one 4 s wait in all.
            // Saved lists not checked for a day are looked up first (DMRelayRefresh rule 1).
            await DMRelayListDates.shared.refreshStale(Array(members))
            let deadline = Date().addingTimeInterval(DMRelayWait.cap)
            let asked = await self.askRecipientRelayLists(Array(members), deadline: deadline)
            for member in members {
                guard let event = wraps[member] else { continue }
                for relayURL in await self.fetchRecipientDMRelays(member, asked: asked, deadline: deadline, refreshed: true) {
                    self.publishAuthenticated(event, url: relayURL, sender: me)
                }
            }
            if self.switchGeneration == generation { self.publishToInbox(selfWrap) }
            for relayURL in ownRelays {
                self.publishAuthenticated(selfWrap, url: relayURL, sender: me)
            }
        }
    }
}
