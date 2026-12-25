import Foundation
import Combine
import SwiftUI

extension NostrService {
    /// Posts an event to the local relay and broadcasts to configured relays
    /// - Parameter directBroadcast: false when the caller broadcasts the event
    ///   itself (ModePostPublisher does, to report each relay's answer).
    /// `onBroadcastOutcome`, when given, is called once on the main thread:
    /// `.accepted` as soon as one broadcast relay takes the event, `.refused`
    /// if none has after a few quiet retries. Without it, nothing changes.
    /// `reach`, when given, is told every relay the direct broadcast goes to
    /// and each one's answer (a profile save's "Sent to N relays").
    func postEvent(_ event: NostrEvent, directBroadcast: Bool = true,
                   onBroadcastOutcome: ((BroadcastTally.Outcome) -> Void)? = nil,
                   reach: ProfileReachTracker? = nil) {
        #if DEBUG
        print("NostrService: postEvent called – id=\(event.id.prefix(8)) kind=\(event.kind) sig=\(event.sig.prefix(8))")
        #endif
        // Note: the relay-activity red dot is driven solely by inbound events from
        // others (see RelayProcessManager), so self-authored posts never trigger it.
        stampOwnRelayListPost(event)

        // Update local state immediately for instant feedback
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.markSeen(event.id) {
                self.events.insert(event, at: 0)
                self.events.sort(by: { $0.created_at > $1.created_at })

                // Extract media URLs and add to noteMedia
                let urls = NoteTagging.contentMediaIsAuthors(kind: event.kind)
                    ? self.extractMediaURLs(from: event.content)
                    : []
                let items = urls.map { url in
                    let mime = Self.mimeFromExtension(url)
                    let mediaType = Self.mediaTypeFromMime(mime, url: url)
                    return MediaItem(id: UUID(), url: url, type: mediaType, dateAdded: event.createdAtDate, pubkey: event.pubkey, tags: event.tags, mimeType: mime)
                }
                if !items.isEmpty {
                    self.noteMedia.append(contentsOf: items)
                }

                self.eventUpdateSubject.send()
            }
        }

        let eventDict: [String: Any] = [
            "id": event.id,
            "pubkey": event.pubkey,
            "created_at": event.created_at,
            "kind": event.kind,
            "tags": event.tags,
            "content": event.content,
            "sig": event.sig
        ]

        let msg = ["EVENT", eventDict] as [Any]

        guard let data = try? JSONSerialization.data(withJSONObject: msg),
              let str = String(data: data, encoding: .utf8) else { return }

        // Cache raw event JSON immediately so rebroadcast + NIP-18 repost embedding
        // work without waiting for the event to echo back from the relay.
        if event.kind == 1 || event.kind == 6 || event.kind == 30023 || event.kind == NIP10Thread.commentKind || event.kind == NIP88Poll.kind {
            if let evData = try? JSONSerialization.data(withJSONObject: eventDict, options: []),
               let evJSON = String(data: evData, encoding: .utf8) {
                FeedService.shared.cacheRawEvent(id: event.id, json: evJSON)
            }
        }

        // 1. Post to local relay, unless the vault takes the note (sync
        //    pick 1, vaultHandoff(for:)): then steps 1, 1b and 3 wait for its
        //    answer, at most VaultHandoffDecision.hold.
        //    Another account's note is only stored there (?pulled=1): the
        //    relay blasts on the owner's list (#3939, Tron M3).
        let handoff = directBroadcast ? vaultHandoff(for: event) : nil
        if handoff == nil {
            if ConfigService.shared.config.ownRelayBlasts(author: event.pubkey) {
                writeToOwnRelay(str, eventId: event.id)
            } else {
                keepHandedOffNote(eventDict)
            }
        }

        #if os(iOS)
        // 1b. A copy for the owner's home vault (a kiosk phone on the mesh), if one is set.
        //     After the vault's answer on a hand-off (postThroughVault).
        if handoff == nil { HomeVaultSender.shared.enqueue(eventDict: eventDict) }
        // 1c. A copy for the owner's browser relay (a nostrvault.app page on the mesh), if one is set.
        BrowserRelaySender.shared.enqueue(eventDict: eventDict)
        #endif

        // 2. A copy to the inbox relays of everyone the event tags
        //    (NIP-65). See NostrService+InboxBroadcast.
        sendToTaggedInboxes(event, eventDict: eventDict)

        // 3. Direct broadcast, or the vault's hand-off (see step 1).
        if let handoff {
            postThroughVault(event, eventDict: eventDict, message: str, handoff: handoff, onBroadcastOutcome: onBroadcastOutcome)
        } else if directBroadcast {
            broadcastDirect(event, eventDict: eventDict, onBroadcastOutcome: onBroadcastOutcome, reach: reach)
        } else {
            onBroadcastOutcome?(.refused)
        }
    }

    /// Step 1 of postEvent: the note to this device's own relay on the plain
    /// address, so its relay blasts it and keeps its retry queue.
    func writeToOwnRelay(_ str: String, eventId: String) {
        // Post to local relay — reuse the feed's already-connected socket
        // (the nostr way: one connection, send EVENT through it, no new TLS handshake)
        let relayReady = RelayProcessManager.shared.isRunning && !RelayProcessManager.shared.isBooting
        if relayReady {
            let localURLString = ConfigService.shared.config.nostrURL
            if FeedService.shared.sendToLocalRelay(str) {
                // Sent through existing feed connection
            } else if let existing = clients[localURLString], existing.connectionState == .connected {
                existing.send(text: str)
            } else if let localURL = URL(string: localURLString) {
                // Last resort: temporary client
                let localClient = WebSocketClient()
                localClient.isTemporary = true

                localClient.$connectionState
                    .receive(on: DispatchQueue.main)
                    .sink { state in
                        if state == .connected {
                            localClient.send(text: str)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                                localClient.disconnect()
                            }
                        }
                    }
                    .store(in: &cancellables)

                localClient.connect(url: localURL)
                trackTemporaryClient(localClient)
            }
        } else {
            #if DEBUG
            print("NostrService: ⚠️ Local relay not ready — event \(eventId.prefix(8)) will reach network via direct blast only")
            #endif
        }
    }

    /// Step 3 of postEvent: every event goes to the blastr relays from here
    /// too, not only through the local relay. See
    /// RelayConfiguration.directBroadcastRelays for why.
    private func broadcastDirect(_ event: NostrEvent, eventDict: [String: Any],
                                 onBroadcastOutcome: ((BroadcastTally.Outcome) -> Void)?,
                                 reach: ProfileReachTracker? = nil) {
        let relays = directBroadcastRelays(for: event)
        // The author's own kind 10002 write relays decide "Posted"; the
        // relays above still get it. See PublishTargets.
        let send: ([String]?) -> Void = { [weak self] authorWrite in
            guard let self else { return }
            let plan = PublishTargets.plan(authorWriteRelays: authorWrite, appWriteRelays: relays)
            reach?.begin(relays: plan.all)
            let observe: ((String, Bool, String) -> Void)? = reach.map { r in { r.record(relay: $0, success: $1, message: $2) } }
            if let onBroadcastOutcome {
                if !plan.alsoSend.isEmpty { self.broadcastRawEvent(eventDict, to: plan.alsoSend, onRelayResult: observe) }
                self.broadcastConfirmed(eventDict, to: plan.confirmed, attemptsLeft: 3, observe: observe, completion: onBroadcastOutcome)
            } else {
                self.broadcastRawEvent(eventDict, to: plan.all, onRelayResult: observe)
            }
        }
        if event.kind == 10002 {
            send(ProfileRepository.parseRelayListTags(event.tags).write)
        } else if let known = outboxRelays[event.pubkey] {
            send(known)
        } else {
            // Not loaded yet (fresh install, or an account made in another
            // app): looked up first, briefly.
            Task { @MainActor [weak self] in
                guard let self else { return }
                let list = await self.fetchNewestReplaceable(kind: 10002, for: event.pubkey,
                                                             alsoAsk: ["wss://purplepag.es", "wss://user.kindpag.es"], timeout: 4)
                let parsed = list.map { ProfileRepository.parseRelayListTags($0.tags) }
                let write = parsed?.write ?? []
                // fetchNewestReplaceable only returns a signed copy.
                if let list, let parsed, !write.isEmpty, self.outboxRelays[event.pubkey] == nil {
                    self.applyRelayList(parsed, pubkey: event.pubkey, createdAt: list.created_at)
                }
                send(write)
            }
        }
    }

    /// The app's broadcast list for `event`: the same list the relay blasts
    /// to, so a Mac reached over the mesh is asked too and its OK confirms
    /// the post, plus the kind's extras.
    func directBroadcastRelays(for event: NostrEvent) -> [String] {
        #if os(iOS)
        let mesh = RelayConfiguration.macMeshRelay
        #else
        let mesh: RelayConfiguration.MacMeshRelay? = nil
        #endif
        return RelayConfiguration.directBroadcastRelays(
            kind: event.kind,
            tags: event.tags,
            // The author's own account's list, never the owner's for another
            // account's note (#3939).
            blastrRelays: RelayConfiguration.blastrRelays(config: ConfigService.shared.config, mesh: mesh, author: event.pubkey),
            ownerWriteRelays: outboxRelays[event.pubkey] ?? []
        )
    }

    /// Sends to `relays` and reports a single outcome. When every relay
    /// refuses or times out it tries again, a little later each time, before
    /// giving up: a slow relay shouldn't read as a failed post.
    /// `observe` hears every relay's answer, on every attempt.
    func broadcastConfirmed(_ eventDict: [String: Any], to relays: [String], attemptsLeft: Int,
                                    observe: ((String, Bool, String) -> Void)? = nil,
                                    completion: @escaping (BroadcastTally.Outcome) -> Void) {
        var tally = BroadcastTally(relayCount: relays.count)
        if tally.outcome != nil {
            completion(.refused)
            return
        }
        broadcastRawEvent(eventDict, to: relays) { [weak self] relay, success, message in
            observe?(relay, success, message)
            switch tally.record(relay: relay, success: success, message: message) {
            case .accepted?:
                completion(.accepted)
            case .refused? where attemptsLeft > 1:
                let delay: TimeInterval = attemptsLeft > 2 ? 3 : 8
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    self?.broadcastConfirmed(eventDict, to: relays, attemptsLeft: attemptsLeft - 1, observe: observe, completion: completion)
                }
            case .refused?:
                completion(.refused)
            case nil:
                break
            }
        }
    }

    /// Broadcasts a raw signed event dict (including sig) to configured Blastr relays.
    /// Use this to re-broadcast an existing event without re-signing it.
    /// If `onRelayResult` is provided, it's called for each relay with (relayURL, success, message).
    /// `extraRelays` are sent to as well, e.g. diVine's relay for a diVine.
    func broadcastRawEvent(_ eventDict: [String: Any], extraRelays: [String] = [], onRelayResult: ((String, Bool, String) -> Void)? = nil) {
        // The author's own account's write relays (#3939): an owner event
        // sent while another account is shown, or the other way round, never
        // goes out on the other account's list.
        var relays = ConfigService.shared.config.writeRelays(forAuthor: eventDict["pubkey"] as? String ?? "")
        for extra in extraRelays where !relays.contains(extra) {
            relays.append(extra)
        }
        broadcastRawEvent(eventDict, to: relays, onRelayResult: onRelayResult)
    }

    /// Broadcasts a raw signed event dict to exactly `relays`, no defaults added.
    func broadcastRawEvent(_ eventDict: [String: Any], to relays: [String], onRelayResult: ((String, Bool, String) -> Void)? = nil) {
        let msg = ["EVENT", eventDict] as [Any]
        guard let data = try? JSONSerialization.data(withJSONObject: msg),
              let str = String(data: data, encoding: .utf8) else { return }

        let eventId = eventDict["id"] as? String
        for urlStr in relays {
            guard let url = URL(string: urlStr) else { continue }
            let client = WebSocketClient()
            client.isTemporary = true
            // NIP-42 on your own relays (RelayAuthResponder, A-O9): an
            // "auth-required:" refusal is signed for and the EVENT sent again.
            client.answerRelayAuth()
            var hasReported = false
            var sent = false

            client.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { message in
                    guard !hasReported,
                          let msgData = message.data(using: .utf8),
                          let json = try? JSONSerialization.jsonObject(with: msgData) as? [Any],
                          json.count >= 3,
                          let type = json.first as? String,
                          type == "OK" else { return }
                    // This event's OK only: the relay also answers our AUTH with one.
                    if let eventId, (json[1] as? String) != eventId { return }
                    let success = json[2] as? Bool ?? false
                    let relayMsg = json.count >= 4 ? (json[3] as? String ?? "") : ""
                    // Refused until we sign in, and signing is under way: wait
                    // for the answer to the resend (the timeout below holds too).
                    if !success, let eventId, client.takeAuthRefusal(eventId) { return }
                    hasReported = true
                    onRelayResult?(urlStr, success, relayMsg)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        client.disconnect()
                    }
                }
                .store(in: &cancellables)

            client.$connectionState
                .receive(on: DispatchQueue.main)
                .sink { state in
                    if state == .connected {
                        client.send(text: str)
                        sent = true
                        // 10 s, held while a slow (bunker) sign-in is pending.
                        client.schedulePublishTimeout(eventId: eventId, isDone: { hasReported }) {
                            hasReported = true
                            if let eventId { client.forgetAuthRetry(eventId) }
                            onRelayResult?(urlStr, false, "timeout")
                            client.disconnect()
                        }
                    } else if state == .error && !hasReported {
                        hasReported = true
                        // Dropped after the send: the relay may have it.
                        onRelayResult?(urlStr, false, sent ? "timeout" : "connection failed")
                    }
                }
                .store(in: &cancellables)

            client.connect(url: url)
            trackTemporaryClient(client)
        }
    }
}
