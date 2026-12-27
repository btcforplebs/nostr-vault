import Foundation
import Combine

extension DMService {
    // MARK: - NIP-17 Processing

    func handleIncomingGiftWrap(_ event: NostrEvent) {
        guard event.kind == 1059 else { return }
        guard !seenGiftWrapIds.contains(event.id) else { return }
        guard Self.isAuthentic(event) else { return }

        seenGiftWrapIds.insert(event.id)
        trimSeenGiftWrapIdsIfNeeded()
        readProgress.queued(event.id)
        // The relay's copy came back (a refresh): it is being tried now.
        if signerWaiting.removeValue(forKey: event.id) != nil {
            waitingForSignerCount = signerWaiting.count
        }

        pendingGiftWraps.append(event)
        startGiftWrapWorkersIfNeeded()
    }

    private func startGiftWrapWorkersIfNeeded() {
        // The cache says which wraps are already open; wait for it.
        guard cacheLoaded else { return }
        while giftWrapWorkers < maxGiftWrapWorkers && !pendingGiftWraps.isEmpty {
            giftWrapWorkers += 1
            let generation = switchGeneration
            Task { await drainGiftWraps(generation: generation) }
        }
    }

    private func drainGiftWraps(generation: UInt64) async {
        // One key lookup for the whole backlog (GiftWrapDrainKey).
        let key = GiftWrapDrainKey()
        while generation == switchGeneration, let next = popNewestGiftWrap() {
            await processGiftWrap(next, generation: generation, key: key)
        }
        giftWrapWorkers -= 1
        // Work queued for a new account while this worker was finishing.
        startGiftWrapWorkersIfNeeded()
    }

    /// The cache has loaded: wraps that queued meanwhile and turn out to be
    /// open already (or known unreadable) are dropped, the rest are opened.
    func resumeGiftWrapsAfterCacheLoad(known: Set<String>) {
        pendingGiftWraps.removeAll { known.contains($0.id) }
        dmsOpened(known)
        startGiftWrapWorkersIfNeeded()
    }

    /// Newest first, so the latest messages appear before the backlog.
    private func popNewestGiftWrap() -> NostrEvent? {
        guard let index = pendingGiftWraps.indices.max(by: {
            pendingGiftWraps[$0].created_at < pendingGiftWraps[$1].created_at
        }) else { return nil }
        return pendingGiftWraps.remove(at: index)
    }

    private func processGiftWrap(_ event: NostrEvent, generation: UInt64, key: GiftWrapDrainKey) async {
        // A bunker is never asked while the app is not in front (Background
        // App Refresh): wait, unasked, for the next foreground.
        guard mayAskActiveSigner else {
            signerWorkHeld = true
            waitForSigner(event, autoRetry: false)
            return
        }
        // The signer refused this one: only the inbox's Retry asks again.
        guard refusedWraps.mayAsk(event.id) else {
            waitForSigner(event, autoRetry: false)
            return
        }
        // The signer is not answering: wait with the others, no request.
        guard signerGate.mayAsk(event.id) else {
            waitForSigner(event, autoRetry: true)
            return
        }
        var usedKey: String?
        do {
            // Verify account hasn't switched since we started processing
            guard self.switchGeneration == generation else { return }

            let recipientPrivkey = try await key.privateKey(
                isBunker: { ConfigService.shared.config.activeSigningMode() == "nip46" },
                { try await self.activePrivateKey() })
            usedKey = recipientPrivkey

            let opened = try await NIP17Service.unwrapGiftWrapAsync(event, recipientPrivkey: recipientPrivkey)
            let (senderPubkey, content, timestamp, rumorTags) = (opened.senderPubkey, opened.content, opened.timestamp, opened.rumorTags)

            // Re-check after async decryption
            guard self.switchGeneration == generation else { return }
            // Before any early return below: a probe that opened releases the rest.
            signerAnswered(event.id)
            // An alert waiting for this DM is decided once it is stored (or not).
            defer {
                LocalNotificationService.shared.dmOpened(event.id)
                dmsOpened([event.id])
            }

            let ownPubkey = self.loadedAccountPubkey
            let isFromMe = senderPubkey == ownPubkey

            // The conversation: everyone in it but you, from the sender and
            // every `p` (DMRoom). One other person keeps their pubkey as the id.
            let rumorPTagPubkeys = rumorTags
                .filter { $0.count >= 2 && $0[0] == "p" }
                .map { $0[1] }
            let counterpartyPubkey = DMRoom.id(sender: senderPubkey, pTags: rumorPTagPubkeys, me: ownPubkey)

            // A reaction goes on its message, never in the list (DMService+Reactions).
            if opened.kind == 7 || opened.kind == 5 {
                if opened.kind == 7 {
                    receiveReaction(opened, wrapId: event.id, in: counterpartyPubkey)
                } else {
                    receiveReactionDelete(opened, wrapId: event.id, in: counterpartyPubkey)
                }
                refusedWraps.answered(event.id)
                return
            }

            let message = DMMessage(
                id: event.id,
                senderPubkey: senderPubkey,
                content: content,
                timestamp: timestamp,
                isFromMe: isFromMe,
                rumorId: opened.rumorId,
                replyTo: DMReply.parent(in: rumorTags, kind: opened.kind),
                emoji: MessageEmoji.of(content, tags: rumorTags)
            )
            // Kept even from a blocked sender (hidden, not lost), but never unread.
            // Nor into the thread open on screen (DMUnreadRule).
            let unread = DMUnreadRule.countsAsUnread(
                mayAlert: BlockedPeople.mayAlert(sender: senderPubkey, isFromMe: isFromMe,
                                                 blocked: ConfigService.shared.activeAccountBlockedHexPubkeys),
                conversation: counterpartyPubkey, visibleConversation: visibleConversation,
                appInForeground: LocalNotificationService.shared.appInForeground)

            #if DEBUG
            print("Received DM from \(senderPubkey.prefix(8)): \(content.prefix(50))")
            #endif

            if let idx = conversations.firstIndex(where: { $0.id == counterpartyPubkey }) {
                guard !conversations[idx].messages.contains(where: { $0.id == event.id }) else { return }

                // If this is our own message returning from the relay, replace the
                // optimistic placeholder (which has a UUID id) with the real event.
                if isFromMe {
                    // However long the signer took (DMEchoMatch, B12), and
                    // only the bubble this very wrap was sent for.
                    let sentFor = sentSelfWrapIds.bubble(for: event.id)
                    if let msgIdx = conversations[idx].messages.lastIndex(where: {
                        DMEchoMatch.isEcho(id: $0.id, isFromMe: $0.isFromMe, isFailed: $0.isFailed, sentFor: sentFor)
                    }) {
                        conversations[idx].messages[msgIdx] = message
                        sentSelfWrapIds.landed(event.id)
                        seenGiftWrapIds.insert(event.id)
                        saveConversations()
                        return
                    }
                }
            }
            // One write to the published list per message (DMConversationInsert).
            var list = conversations
            let isNew = DMConversationInsert.add(message, unread: unread, to: counterpartyPubkey, in: &list)
            conversations = list
            if isNew { adoptParkedReactions(counterpartyPubkey) }
            dmUpdateSubject.send()
            saveConversations()
            refusedWraps.answered(event.id)
            // The signer answered: the next failure starts the backoff over.
            if signerWaiting.isEmpty { signerRetryAttempt = 0 }
        } catch {
            #if DEBUG
            print("Failed to unwrap gift wrap: \(error)")
            #endif
            guard self.switchGeneration == generation else { return }
            dmNotOpened(event.id, error, usedKey: usedKey)
            if Self.openFailure(error, usedKey: usedKey).isUnreadable(account: loadedAccountPubkey) {
                // Not a chat message, or this account's own key can't open
                // it: it will not change, so never try it again.
                rememberUnreadableGiftWrap(event.id)
                refusedWraps.answered(event.id)
                signerAnswered(event.id)
                return
            }
            // No key, or the signer was offline, timed out or refused: keep it.
            let mayAnswerLater = Self.signerMayAnswerLater(error)
            if mayAnswerLater {
                signerGate.noAnswer()
            } else {
                // Refused or an error that asking again won't change.
                refusedWraps.refused(event.id)
                signerAnswered(event.id)
            }
            waitForSigner(event, autoRetry: mayAnswerLater)
        }
    }

    /// `usedKey`: the key in the app that tried, nil for a remote signer.
    static func openFailure(_ error: Error, usedKey: String?) -> GiftWrapOpenFailure {
        if error is NIP17Service.NIP17Error { return .notAMessage }
        switch error {
        case NIP44Service.NIP44Error.decryptionFailed, NIP04Service.NIP04Error.decryptionFailed:
            return .localDecryptFailed(keyPubkey: usedKey.flatMap(publicKey(ofPrivateKey:)))
        default:
            return .notTried
        }
    }

    private static func publicKey(ofPrivateKey hex: String) -> String? {
        guard let pk = withCStrings([hex], { p in GetPublicKeyC(p[0]) }) else { return nil }
        defer { free(pk) }
        return String(cString: pk)
    }

    private func rememberUnreadableGiftWrap(_ id: String) {
        guard unreadableGiftWrapIds.insert(id).inserted else { return }
        if unreadableGiftWrapIds.count > maxUnreadableGiftWrapIds {
            unreadableGiftWrapIds = Set(unreadableGiftWrapIds.shuffled().prefix(maxUnreadableGiftWrapIds))
        }
        saveUnreadableGiftWrapIds()
    }
}
