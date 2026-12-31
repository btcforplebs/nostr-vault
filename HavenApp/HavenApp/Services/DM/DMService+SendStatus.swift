import Foundation

/// "Sending…" until a relay of theirs takes a message, then sent; "Not sent"
/// with Try again and Remove when none does. Web: `net/dms.js` sendMessage.
/// The rule itself is DMDelivery; this applies it to the thread.
extension DMService {
    struct PendingDelivery {
        var tally: DMDelivery
        let conversation: String
        /// The account that sent it: the outcome goes to its thread even if
        /// another account is loaded by the time the relays answer.
        let account: String
        /// Whom it is for, and every relay it has gone to so far.
        let recipient: String
        var tried: [String]
        /// Sends the already signed message to one relay. The second round
        /// uses it too, so nothing is signed or wrapped again and it still
        /// goes out as the account that wrote it.
        let publish: (String, @escaping (Bool) -> Void) -> Void
        /// Runs once, when the first relay of theirs takes it.
        let onDelivered: () -> Void
        /// 1, then 2 once the second round began: there is never a third.
        var round = 1
        /// The first round's failure, while the second round's lookup runs.
        var lookingUp: DMDelivery.Outcome?
    }

    /// Sends message `messageId` to `relays` through `publish` and waits on
    /// their answers. If every one fails, `recipient`'s list is looked up
    /// fresh once and the same message goes to the relays not tried yet;
    /// only then is it Not delivered (DMRelayRefresh rule 2, issue 4529).
    func deliver(messageId: String, conversation: String, account: String, recipient: String, relays: [String],
                 publish: @escaping (String, @escaping (Bool) -> Void) -> Void, onDelivered: @escaping () -> Void) {
        let tally = DMDelivery(relayCount: relays.count)
        pendingDeliveries[messageId] = PendingDelivery(tally: tally, conversation: conversation, account: account,
                                                       recipient: recipient, tried: relays, publish: publish,
                                                       onDelivered: onDelivered)
        DispatchQueue.main.asyncAfter(deadline: .now() + DMDelivery.deadline) { [weak self] in
            Task { @MainActor in self?.recordDelivery(messageId, accepted: nil) }
        }
        // No relays at all: nothing to wait for, straight to the fresh lookup.
        if let outcome = tally.outcome { decided(messageId, outcome) }
        send(messageId, to: relays, round: 1, publish: publish)
    }

    private func send(_ messageId: String, to relays: [String], round: Int,
                      publish: (String, @escaping (Bool) -> Void) -> Void) {
        for relay in relays {
            publish(relay) { [weak self] accepted in
                Task { @MainActor in self?.recordDelivery(messageId, accepted: accepted, round: round) }
            }
        }
    }

    /// One relay's answer (`accepted`, for the round it was sent in), or the
    /// deadline passing (nil), which also ends any second round.
    func recordDelivery(_ messageId: String, accepted: Bool?, round: Int = 0) {
        guard var pending = pendingDeliveries[messageId] else { return }
        let outcome: DMDelivery.Outcome?
        if let accepted {
            guard round == pending.round, pending.lookingUp == nil else { return }
            outcome = pending.tally.record(accepted: accepted)
        } else {
            outcome = pending.tally.expire() ?? pending.lookingUp
            pending.round = 2
            pending.lookingUp = nil
        }
        pendingDeliveries[messageId] = pending
        if let outcome { decided(messageId, outcome) }
    }

    /// A round ended. The first one failing starts the second; anything else is final.
    private func decided(_ messageId: String, _ outcome: DMDelivery.Outcome) {
        guard var pending = pendingDeliveries[messageId] else { return }
        guard case .failed = outcome, pending.round == 1 else { return settle(messageId, outcome) }
        pending.round = 2
        pending.lookingUp = outcome
        pendingDeliveries[messageId] = pending
        let (recipient, tried) = (pending.recipient, pending.tried)
        Task { @MainActor [weak self] in
            let more = await DMRelayListDates.shared.untriedRelays(for: recipient, tried: tried)
            // Gone or no longer looking up: the deadline already ended it.
            guard let self, var now = self.pendingDeliveries[messageId], now.lookingUp != nil else { return }
            now.lookingUp = nil
            if !more.isEmpty {
                now.tally = DMDelivery(relayCount: more.count, earlier: now.tried.count)
                now.tried += more
            }
            self.pendingDeliveries[messageId] = now
            guard !more.isEmpty else { return self.settle(messageId, outcome) }
            self.send(messageId, to: more, round: 2, publish: now.publish)
        }
    }

    private func settle(_ messageId: String, _ outcome: DMDelivery.Outcome) {
        guard let pending = pendingDeliveries.removeValue(forKey: messageId) else { return }
        let (state, failure): (DMSendState?, String?) = {
            if case .failed(let why) = outcome { return (.failed, why) }
            return (nil, nil)
        }()
        if pending.account == loadedAccountPubkey {
            setSendState(messageId, in: pending.conversation, state: state, failure: failure)
        } else {
            // Another account is loaded (its threads are in memory now): the
            // outcome goes into the sender's cache file instead.
            setSendStateInCache(messageId, in: pending.conversation, account: pending.account,
                                state: state, failure: failure)
        }
        if case .delivered = outcome {
            resends.removeValue(forKey: messageId)
            pending.onDelivered()
        }
    }

    func setSendState(_ messageId: String, in conversation: String, state: DMSendState?, failure: String?) {
        guard let c = conversations.firstIndex(where: { $0.id == conversation }),
              let m = conversations[c].messages.firstIndex(where: { $0.id == messageId }) else { return }
        conversations[c].messages[m].sendState = state
        conversations[c].messages[m].sendFailure = failure
        dmUpdateSubject.send()
        saveConversations()
    }

    /// Whether Try again can send `message` once more. A photo message is
    /// its locked link: after a relaunch its file tags are gone, so only
    /// Remove is offered (the photo can be sent again from the composer).
    func canResend(_ message: DMMessage) -> Bool {
        guard message.isFailed else { return false }
        // A group chat's Try again goes only to the members it missed, which
        // only this run knows: after a relaunch it would go to everyone again,
        // twice to all who had it (Tron, #2948 MUST 2). Remove only.
        let inRoom = self.message(withEventId: message.id).map { DMRoom.isRoom($0.conversationId) } ?? false
        guard DMRoomDelivery.mayRetry(inRoom: inRoom, hasResend: resends[message.id] != nil) else { return false }
        return resends[message.id] != nil || !message.content.contains(DMFile.marker)
    }

    /// Try again: signs and sends the same message afresh as a new bubble,
    /// and drops the failed one once the new one is on its way. If signing
    /// fails, the failed bubble stays and says why.
    func resendFailed(_ messageId: String, in conversation: String) async {
        guard let c = conversations.firstIndex(where: { $0.id == conversation }),
              let message = conversations[c].messages.first(where: { $0.id == messageId }),
              canResend(message), resending.insert(messageId).inserted else { return }
        defer { resending.remove(messageId) }
        let send = resends[messageId] ?? { [weak self] in
            try await self?.sendDM(content: message.content, to: conversation, useNIP04: message.isNIP04)
        }
        do {
            try await send()
            dropFailed(messageId, in: conversation)
        } catch {
            setSendState(messageId, in: conversation, state: .failed, failure: "Not sent: \(error.localizedDescription)")
        }
    }

    /// Remove: takes a not-sent message out of the thread. Not while a Try
    /// again is sending it: it would go out after you removed it.
    func removeFailed(_ messageId: String, in conversation: String) {
        guard !resending.contains(messageId) else { return }
        dropFailed(messageId, in: conversation)
    }

    private func dropFailed(_ messageId: String, in conversation: String) {
        resends.removeValue(forKey: messageId)
        guard let c = conversations.firstIndex(where: { $0.id == conversation }) else { return }
        let before = conversations[c].messages.count
        conversations[c].messages.removeAll { $0.id == messageId && $0.isFailed }
        guard conversations[c].messages.count != before else { return }
        dmUpdateSubject.send()
        saveConversations()
    }
}
