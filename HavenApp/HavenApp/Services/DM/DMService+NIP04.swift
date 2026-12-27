import Foundation
import Combine

extension DMService {
    // MARK: - NIP-04 Processing

    func processNIP04Message(_ message: String) {
        guard let data = message.data(using: .utf8) else { return }

        do {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [Any],
                  json.count >= 2,
                  let type = json.first as? String else {
                return
            }

            switch type {
            case "EVENT":
                if let eventData = json[safe: 2] as? [String: Any],
                   let eventJSON = try? JSONSerialization.data(withJSONObject: eventData),
                   let event = try? JSONDecoder().decode(NostrEvent.self, from: eventJSON) {
                    DispatchQueue.main.async {
                        if event.kind == 1059 {
                            guard Self.isAuthentic(event) else { return }
                            self.handleIncomingGiftWrap(event)
                        } else {
                            self.handleIncomingNIP04(event)
                        }
                    }
                }
            default:
                break
            }
        } catch {
            #if DEBUG
            print("❌ Failed to process NIP-04 message: \(error)")
            #endif
        }
    }

    func handleIncomingNIP04(_ event: NostrEvent) {
        guard event.kind == 4 else { return }
        guard !seenGiftWrapIds.contains(event.id) else { return }
        readProgress.queued(event.id)
        // Until the cache loads, `seenGiftWrapIds` does not know which DMs are
        // already in the inbox; deciding now would decrypt a cached message
        // again and count it unread. Held and replayed by `applyLoadedCache`.
        guard cacheLoaded else {
            if !pendingNIP04.contains(where: { $0.id == event.id }) { pendingNIP04.append(event) }
            return
        }
        // Checked before marking the id seen, so a forged copy carrying a real
        // event's id cannot shadow the real one.
        guard Self.isAuthentic(event) else { return }

        // Watch-only: no key to decrypt NIP-04. Skip WITHOUT marking the event
        // seen (so a later unlock/reconnect can still process it) and warn once,
        // rather than logging a "no key" failure per DM across a catch-up batch.
        guard canDecryptNIP04() else {
            if !warnedNIP04Unavailable {
                warnedNIP04Unavailable = true
                #if DEBUG
                print("ℹ️ Watch-only: NIP-04 DM decryption unavailable (no signing key) — skipping inbound DMs")
                #endif
            }
            return
        }

        seenGiftWrapIds.insert(event.id)
        trimSeenGiftWrapIdsIfNeeded()
        leavesSignerWaiting(event)
        pendingNIP04.append(event)
        startNIP04WorkerIfNeeded()
    }

    /// One at a time, like gift wraps, so a backlog doesn't put hundreds of
    /// requests in front of a remote signer at once.
    private func startNIP04WorkerIfNeeded() {
        guard cacheLoaded, !nip04WorkerRuns, !pendingNIP04.isEmpty else { return }
        nip04WorkerRuns = true
        let generation = switchGeneration
        Task {
            // One key lookup for the whole backlog (GiftWrapDrainKey).
            let key = GiftWrapDrainKey()
            while generation == switchGeneration, let next = popNext(&pendingNIP04, kind: 4) {
                await processNIP04(next, generation: generation, key: key)
            }
            nip04WorkerRuns = false
            // Work queued for a new account while this one was finishing.
            startNIP04WorkerIfNeeded()
        }
    }

    private func processNIP04(_ event: NostrEvent, generation: UInt64, key: GiftWrapDrainKey) async {
        // The same three waits as a gift wrap (processGiftWrap): the app is
        // not in front, the signer refused this one, or it isn't answering.
        guard mayAskActiveSigner else {
            signerWorkHeld = true
            waitForSigner(event, autoRetry: false)
            return
        }
        guard refusedWraps.mayAsk(event.id) else {
            waitForSigner(event, autoRetry: false)
            return
        }
        guard signerLines[4, default: .init()].mayAsk(event.id, large: DMSignerLine.isLarge(event.content)) else {
            waitForSigner(event, autoRetry: true)
            return
        }
        var usedKey: String?
        do {
            // nil for a bunker account: the signer opens it.
            let ownPrivkey = try await key.privateKey(
                isBunker: { ConfigService.shared.config.activeSigningMode() == "nip46" },
                { try await self.activePrivateKey() })
            usedKey = ownPrivkey
            // Verify account hasn't switched since we started processing
            guard self.switchGeneration == generation else { return }

            let ownPubkey = self.loadedAccountPubkey
            let isFromMe = event.pubkey == ownPubkey

            // Determine counterparty
            let counterpartyPubkey: String
            if isFromMe {
                // I sent this — counterparty is in the "p" tag
                counterpartyPubkey = event.tags.first(where: { $0.count >= 2 && $0[0] == "p" })?[1] ?? ""
            } else {
                // Someone sent to me — counterparty is the event author
                counterpartyPubkey = event.pubkey
            }

            guard !counterpartyPubkey.isEmpty else {
                settled(event)
                return
            }

            // Decrypt using NIP-04
            let plaintext: String
            if let ownPrivkey {
                plaintext = try NIP04Service.decrypt(ciphertext: event.content, remotePubkey: counterpartyPubkey, localPrivkey: ownPrivkey)
            } else {
                plaintext = try await NIP04Service.decryptAsync(ciphertext: event.content, remotePubkey: counterpartyPubkey)
            }

            // Verify account hasn't switched during async decryption
            guard self.switchGeneration == generation else { return }
            // Before the early return below: a probe that opened releases the rest.
            signerAnswered(event)
            defer { settled(event) }

            let message = DMMessage(
                id: event.id,
                senderPubkey: event.pubkey,
                content: plaintext,
                timestamp: Date(timeIntervalSince1970: TimeInterval(event.created_at)),
                isFromMe: isFromMe,
                isNIP04: true,
                emoji: MessageEmoji.of(plaintext, tags: event.tags)
            )
            // Nor into the thread open on screen (DMUnreadRule).
            let unread = DMUnreadRule.countsAsUnread(
                mayAlert: BlockedPeople.mayAlert(sender: event.pubkey, isFromMe: isFromMe,
                                                 blocked: ConfigService.shared.activeAccountBlockedHexPubkeys),
                conversation: counterpartyPubkey, visibleConversation: visibleConversation,
                appInForeground: LocalNotificationService.shared.appInForeground)

            if let idx = conversations.firstIndex(where: { $0.id == counterpartyPubkey }),
               conversations[idx].messages.contains(where: { $0.id == event.id }) { return }
            // One write to the published list per message (DMConversationInsert).
            var list = conversations
            DMConversationInsert.add(message, unread: unread, to: counterpartyPubkey, in: &list)
            conversations = list
            dmUpdateSubject.send()
            saveConversations()
        } catch {
            #if DEBUG
            print("Failed to decrypt NIP-04 DM: \(error)")
            #endif
            guard self.switchGeneration == generation else { return }
            notOpened(event, error, usedKey: usedKey)
        }
    }
}
