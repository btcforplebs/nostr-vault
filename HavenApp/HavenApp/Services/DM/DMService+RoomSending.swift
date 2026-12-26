import Foundation

/// Groups plan §4, step 2: a reply in a group chat (DMRoom) goes to everyone
/// in it. NIP-17: one rumor whose `p` tags name every member, sealed and
/// gift-wrapped once per member, plus your own copy.
///
/// It is sent once every member's relays took it (DMRoomDelivery). Anyone it
/// missed is named under the bubble, and Try again sends to them alone, so a
/// member is never dropped without a word. Your own copy goes out only when
/// everyone has it, as with a one-to-one message: a copy that came back
/// earlier would mark a half-sent message as sent on your other devices.
/// Android twin: DMServiceRoomSending.kt.
extension DMService {
    struct PendingRoomDelivery {
        var tally: DMRoomDelivery
        let conversation: String
        let account: String
        /// Publishes your own copy (once, when everyone has the message).
        let onDelivered: () -> Void
        /// Sends the same message again to some members (Try again).
        let resend: ([String]) async throws -> Void
    }

    /// More people than this is not a chat any client sends to one by one;
    /// a list of strangers would also mean that many signer requests.
    static let maxRoomMembers = DMRoom.maxMembers

    static func roomError(_ text: String) -> NSError {
        NSError(domain: "DMService", code: -1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    /// Sends to every member of `room`, or to `only` (a Try again for the
    /// members a first send missed). The rumor names the whole room either
    /// way, so each reply files under the same conversation for everyone.
    func sendRoomDM(content: String, room: String, rumorKind: Int = 14, fileTags: [[String]] = [],
                    shown: String? = nil, rumorTimestamp: Int64? = nil, only: [String]? = nil,
                    replyTo: String? = nil, lock: ChatSendLock? = nil) async throws {
        try check(lock)
        let ownHexPubkey = loadedAccountPubkey
        guard !ownHexPubkey.isEmpty else { throw Self.roomError("No active account loaded") }
        let members = DMRoom.members(room)
        guard members.count >= 2, members.allSatisfy(DMRoom.isHexPubkey), !members.contains(ownHexPubkey) else {
            throw Self.roomError("This group chat's members can't be read.")
        }
        guard members.count <= Self.maxRoomMembers else {
            throw Self.roomError("A group chat can have at most \(Self.maxRoomMembers) other people.")
        }
        let recipients = (only ?? members).filter { members.contains($0) }
        guard !recipients.isEmpty else { return }
        let generation = switchGeneration

        // ── Step 1: every wrap, signed before anything shows ──
        let isNIP46 = ConfigService.shared.config.activeSigningMode() == "nip46"
        let senderPrivkey: String? = isNIP46 ? nil : try await activePrivateKey()
        let rumorPTags = members.map { ["p", $0] }
        // One time for every copy, so all of them are the same rumor.
        let stamp = rumorTimestamp ?? Int64(Date().timeIntervalSince1970)
        func wrap(to recipient: String) async throws -> NostrEvent {
            try await NIP17Service.createGiftWrapAsync(
                content: content, rumorPTags: rumorPTags, giftWrapRecipient: recipient,
                senderHexPrivkey: senderPrivkey, senderHexPubkey: ownHexPubkey,
                rumorKind: rumorKind, fileTags: fileTags + DMReply.tags(parent: replyTo), rumorTimestamp: stamp)
        }
        var wraps: [String: NostrEvent] = [:]
        for recipient in recipients { wraps[recipient] = try await wrap(to: recipient) }
        let selfWrap = try await wrap(to: ownHexPubkey)
        try check(lock)
        guard switchGeneration == generation else {
            throw Self.roomError("The account changed before the message was sent")
        }

        // ── Step 2: show it, as sending ──
        let message = DMMessage(id: UUID().uuidString, senderPubkey: ownHexPubkey, content: shown ?? content,
                                timestamp: Date(), isFromMe: true, sendState: .sending, replyTo: replyTo)
        addSentMessage(message, to: room)
        let resend: ([String]) async throws -> Void = { [weak self] missed in
            // The same rumor time, so the retry is the same rumor the
            // others already hold (one id for the message everywhere).
            try await self?.sendRoomDM(content: content, room: room, rumorKind: rumorKind, fileTags: fileTags,
                                       shown: shown, rumorTimestamp: stamp, only: missed, replyTo: replyTo)
        }
        resends[message.id] = { try await resend(recipients) }
        sentSelfWrapIds.record(wrap: selfWrap.id, bubble: message.id)
        let ownRelays = ownDMInboxRelays()

        // ── Step 3: each member's relays; your copy once all took it ──
        Task { [weak self] in
            guard let self else { return }
            // One relay-list call for every member, then each member's pick,
            // all inside one 4 s wait for lists not cached yet.
            let deadline = Date().addingTimeInterval(DMRelayWait.cap)
            let asked = await self.askRecipientRelayLists(recipients, deadline: deadline)
            let found = await withTaskGroup(of: (String, [String]).self) { group in
                for recipient in recipients {
                    group.addTask { (recipient, await self.fetchRecipientDMRelays(recipient, asked: asked, deadline: deadline)) }
                }
                var out: [String: [String]] = [:]
                for await (member, relays) in group { out[member] = relays }
                return out
            }
            // Published to `relays`; counted only on the member's own (B6).
            let nostr = NostrService.shared
            let lookups = recipients.map {
                (member: $0, relays: found[$0] ?? [],
                 theirs: DMRoomDelivery.theirRelayCount(dmInbox: nostr.dmRelayLists[$0], inbox: nostr.relayLists[$0]))
            }
            let answer = self.beginRoomDelivery(
                messageId: message.id, conversation: room, account: ownHexPubkey,
                relayCounts: lookups.map { ($0.member, $0.theirs) }, resend: resend
            ) { [weak self] in
                guard let self else { return }
                if self.switchGeneration == generation { self.publishToInbox(selfWrap) }
                for relayURL in ownRelays {
                    self.publishAuthenticated(selfWrap, url: relayURL, sender: ownHexPubkey)
                }
            }
            for (member, relays, _) in lookups {
                guard let event = wraps[member] else { continue }
                for relayURL in relays {
                    self.publishAuthenticated(event, url: relayURL, sender: ownHexPubkey) { accepted, _ in
                        answer(member, accepted)
                    }
                }
            }
        }
    }

    /// Starts the tally for a group-chat message; returns where each relay's
    /// answer goes (the member it was for, and whether it took it).
    private func beginRoomDelivery(messageId: String, conversation: String, account: String,
                                   relayCounts: [(String, Int)], resend: @escaping ([String]) async throws -> Void,
                                   onDelivered: @escaping () -> Void) -> (String, Bool) -> Void {
        let tally = DMRoomDelivery(relayCounts: relayCounts.map { (member: $0.0, relays: $0.1) })
        roomDeliveries[messageId] = PendingRoomDelivery(tally: tally, conversation: conversation, account: account,
                                                        onDelivered: onDelivered, resend: resend)
        if let outcome = tally.outcome {
            settleRoom(messageId, outcome)
            return { _, _ in }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + DMDelivery.deadline) { [weak self] in
            Task { @MainActor in
                guard let self, var pending = self.roomDeliveries[messageId] else { return }
                let outcome = pending.tally.expire()
                self.roomDeliveries[messageId] = pending
                if let outcome { self.settleRoom(messageId, outcome) }
            }
        }
        return { [weak self] member, accepted in
            Task { @MainActor in
                guard let self, var pending = self.roomDeliveries[messageId] else { return }
                let outcome = pending.tally.record(member, accepted: accepted)
                self.roomDeliveries[messageId] = pending
                if let outcome { self.settleRoom(messageId, outcome) }
            }
        }
    }

    private func settleRoom(_ messageId: String, _ outcome: DMRoomDelivery.Outcome) {
        guard let pending = roomDeliveries.removeValue(forKey: messageId) else { return }
        let state: DMSendState?
        let failure: String?
        switch outcome {
        case .delivered:
            state = nil
            failure = nil
            resends.removeValue(forKey: messageId)
            pending.onDelivered()
        case .failed(let missed, let why):
            state = .failed
            let names = missed.map { NostrService.shared.profiles[$0]?.bestName ?? String($0.prefix(8)) + "…" }
            failure = DMRoomDelivery.text(missed: names, why: why)
            // Try again goes to the members it missed, not to everyone again.
            resends[messageId] = { try await pending.resend(missed) }
        }
        if pending.account == loadedAccountPubkey {
            setSendState(messageId, in: pending.conversation, state: state, failure: failure)
        } else {
            setSendStateInCache(messageId, in: pending.conversation, account: pending.account,
                                state: state, failure: failure)
        }
    }
}
