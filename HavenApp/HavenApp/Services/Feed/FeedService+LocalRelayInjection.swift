import Foundation
import Combine
import SwiftUI

extension FeedService {
    /// Insert a raw event JSON string into the cache (for own posts / rebroadcast).
    /// Every write to `rawEventCache` must go through here: a writer that
    /// bypasses `rawEventCacheOrder` lets the dict outgrow the order array,
    /// and eviction's removeFirst then traps (the recurring post-time crash).
    /// Keeps a copy of a post you liked on your own relay. Your relay's root
    /// only stores your events and its inbox only events that tag you, so a
    /// liked post lived nowhere local: Relay > Likes > Given then had to find
    /// it on outside relays, which on 2026-10-05 returned 47 of 293. The /feed
    /// store takes any note; it keeps the feed window (7 days, plus a day).
    func keepLikedNoteLocally(id: String) {
        guard let json = rawEventCache[id], let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              dict["id"] as? String == id else { return }
        NostrService.shared.broadcastRawEvent(dict, to: [ConfigService.shared.config.nostrURL + "/feed"])
    }

    func cacheRawEvent(id: String, json: String) {
        if rawEventCache[id] == nil {
            rawEventCacheOrder.append(id)
        }
        rawEventCache[id] = json
        if rawEventCache.count > Self.maxRawEventCacheSize {
            // Clamp so a residual desync degrades to partial eviction
            // instead of trapping in removeFirst.
            let overflow = min(rawEventCache.count - Self.maxRawEventCacheSize,
                               rawEventCacheOrder.count)
            let keysToRemove = rawEventCacheOrder.prefix(overflow)
            for key in keysToRemove { rawEventCache.removeValue(forKey: key) }
            rawEventCacheOrder.removeFirst(overflow)
        }
        if rawEventCache.count > Self.maxRawEventCacheSize {
            // Still over cap: the dict holds keys the order array never
            // tracked. Drop untracked keys until back under the cap.
            let tracked = Set(rawEventCacheOrder)
            for key in rawEventCache.keys.filter({ !tracked.contains($0) }) {
                rawEventCache.removeValue(forKey: key)
                if rawEventCache.count <= Self.maxRawEventCacheSize { break }
            }
        }
    }

    /// Send a raw Nostr message through the already-connected local relay client.
    /// Returns true if sent, false if no connected local client exists.
    func sendToLocalRelay(_ text: String) -> Bool {
        guard let key = localRelayURL?.absoluteString,
              let client = feedClients[key],
              client.connectionState == .connected else {
            return false
        }
        client.send(text: text)
        return true
    }

    // MARK: - Local Relay Injection

    /// Injects an external event into the local relay. Safe to call from any
    /// context — hops to MainActor internally. Filters to feed-relevant kinds
    /// (`FeedNote.timelineKinds`, 7, 9735) and deduplicates via the shared injectedEventIds set.
    nonisolated func injectExternalEvent(_ eventDict: [String: Any], eventId: String) {
        guard let message = Self.injectionMessage(eventDict) else { return }
        let pubkey = eventDict["pubkey"] as? String ?? ""
        DispatchQueue.main.async { [weak self] in
            self?.injectIntoLocalRelay(message, pubkey: pubkey, eventId: eventId)
        }
    }

    /// Injects the event of an external relay message already parsed
    /// (`handleFeedRelayMessage`) into the local relay. Called on
    /// `processingQueue`; the message is built here, off the main thread.
    nonisolated func injectExternalFrame(type: String, json: [Any]) {
        guard type == "EVENT", json.count >= 3,
              let ev = json[2] as? [String: Any],
              let eventId = ev["id"] as? String,
              let message = Self.injectionMessage(ev) else { return }
        let pubkey = ev["pubkey"] as? String ?? ""
        DispatchQueue.main.async { [weak self] in
            self?.injectIntoLocalRelay(message, pubkey: pubkey, eventId: eventId)
        }
    }

    /// The `["EVENT", event]` your relay is sent, for feed-relevant kinds only
    /// (notes, reactions, reposts, zaps).
    nonisolated static func injectionMessage(_ ev: [String: Any]) -> String? {
        guard let kind = ev["kind"] as? Int,
              (FeedNote.timelineKinds + [7, 9735]).contains(kind),
              let data = try? JSONSerialization.data(withJSONObject: ["EVENT", ev] as [Any]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Writes an event to the local relay. Routes owner/whitelisted events to outbox,
    /// external events to /inbox (which has no blast hook, preventing feedback loops).
    private func injectIntoLocalRelay(_ str: String, pubkey: String, eventId: String) {
        // Dedup: skip events already injected this session
        guard !injectedEventIds.contains(eventId) else { return }
        injectedEventIds.insert(eventId)
        if injectedEventIds.count > maxInjectedIds {
            injectedEventIds.removeAll(keepingCapacity: true)
            injectedEventIds.insert(eventId)
        }

        // Both cached in ConfigService: decoding them here ran for every note.
        let isTrackedAuthor = pubkey == ConfigService.shared.ownerHexPubkeyCached
            || ConfigService.shared.whitelistedHexPubkeys.contains(pubkey)

        // Route to the appropriate injection client
        if isTrackedAuthor {
            sendToOutboxInjection(str)
        } else {
            sendToInboxInjection(str)
        }
        // The Vault refresh waits for the relay's OK (injectionAnswered).
    }

    /// Sends a message to the outbox injection client, queuing if not yet connected.
    private func sendToOutboxInjection(_ str: String) {
        if let client = outboxInjectionClient, client.connectionState == .connected {
            client.send(text: str)
            return
        }

        pendingOutboxMessages.append(str)

        // Already connecting, just queue
        if outboxInjectionClient != nil { return }

        // Marked as pulled: the relay stores these and never blasts them back
        // out (PulledInjection).
        guard let url = PulledInjection.url(ConfigService.shared.config.nostrURL) else { return }

        let client = WebSocketClient()
        client.isTemporary = false
        outboxInjectionClient = client
        isInjecting = true

        client.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self = self, state == .connected else { return }
                for pending in self.pendingOutboxMessages {
                    client.send(text: pending)
                }
                self.pendingOutboxMessages.removeAll()
            }
            .store(in: &cancellables)

        watchInjectionAnswers(client)
        client.connect(url: url)
    }

    /// Sends a message to the inbox injection client, queuing if not yet connected.
    private func sendToInboxInjection(_ str: String) {
        if let client = inboxInjectionClient, client.connectionState == .connected {
            client.send(text: str)
            return
        }

        pendingInboxMessages.append(str)

        // Already connecting, just queue
        if inboxInjectionClient != nil { return }

        guard let url = URL(string: ConfigService.shared.config.nostrURL + "/inbox") else { return }

        let client = WebSocketClient()
        client.isTemporary = false
        inboxInjectionClient = client
        isInjecting = true

        client.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self = self, state == .connected else { return }
                for pending in self.pendingInboxMessages {
                    client.send(text: pending)
                }
                self.pendingInboxMessages.removeAll()
            }
            .store(in: &cancellables)

        watchInjectionAnswers(client)
        client.connect(url: url)
    }

    /// Disconnects injection clients (called from pauseFeed).
    func disconnectInjectionClients() {
        outboxInjectionClient?.disconnect()
        outboxInjectionClient = nil
        inboxInjectionClient?.disconnect()
        inboxInjectionClient = nil
        pendingOutboxMessages.removeAll()
        pendingInboxMessages.removeAll()
        isInjecting = false
    }

    /// Hears the relay's answers on an injection socket.
    private func watchInjectionAnswers(_ client: WebSocketClient) {
        client.messageSubject
            .filter(InjectionNotifyGate.isAcceptedOK)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.injectionAnswered() }
            .store(in: &cancellables)
    }

    /// The relay stored an injected event: post `.feedInjectionComplete`
    /// trailing-edge, at most once per `InjectionNotifyGate.minGap`, so the
    /// Vault's store read finds the note and the last OK of a burst is never
    /// dropped.
    private func injectionAnswered() {
        guard let fire = InjectionNotifyGate.fireDate(now: Date(), lastPost: lastInjectionNotification,
                                                      pending: pendingInjectionNotification) else { return }
        pendingInjectionNotification = fire
        let delay = max(0, fire.timeIntervalSinceNow)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.pendingInjectionNotification = nil
            self.lastInjectionNotification = Date()
            NotificationCenter.default.post(name: .feedInjectionComplete, object: nil)
        }
    }
}
