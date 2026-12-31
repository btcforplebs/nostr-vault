import Foundation
import Combine
import SwiftUI

extension NostrService {
    func processMessage(_ message: String, from urlString: String) {
        guard let data = message.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              json.count >= 2,
              let type = json.first as? String else {
            return
        }

        if type == "EOSE", let subId = json[1] as? String {
            // Close historical subscriptions immediately after EOSE
            if subId.contains("-hist-") {
                let closeMsg = ["CLOSE", subId] as [Any]
                if let closeData = try? JSONSerialization.data(withJSONObject: closeMsg),
                   let closeStr = String(data: closeData, encoding: .utf8),
                   let client = clients[urlString] {
                    client.send(text: closeStr)
                    #if DEBUG
                    print("NostrService: Closed historical subscription \(subId)")
                    #endif
                }
            }

            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // Flush any buffered events before marking EOSE complete
                self.flushEventBuffer()
                self.activeSubscriptionCount -= 1
                if self.activeSubscriptionCount <= 0 {
                    self.isFetching = false
                    self.activeSubscriptionCount = 0
                    self.cancelFetchWatchdog()
                }
                // No re-sort here: flushEventBuffer keeps `events` in order,
                // and sorting it again redrew every observer at each EOSE.
                self.eventUpdateSubject.send()
            }
        }

        // AUTH, CLOSED and OK: a fetch socket made with answerRelayAuth()
        // answers NIP-42 itself (RelayAuthResponder, A-O9) before this runs.
        if type != "EVENT" { return }

        guard json.count >= 3, let eventDict = json[2] as? [String: Any] else { return }
        processEvent(eventDict, from: urlString)
    }

    /// One event, from a socket or the direct store read (VaultDirectRead):
    /// the same checks, side tables and buffer either way.
    func processEvent(_ eventDict: [String: Any], from urlString: String) {
        if let eventData = try? JSONSerialization.data(withJSONObject: eventDict),
           let event = try? JSONDecoder().decode(NostrEvent.self, from: eventData) {

            // A wrong clock dated it ahead: it would top the Vault's lists and
            // push the next top-up's since into the future (VaultActivity).
            if VaultActivity.isFuture(event.created_at, now: Int64(Date().timeIntervalSince1970)) { return }

            // Inject feed-relevant events from external relays into the local relay
            // so they persist beyond the current session (e.g. mac relay events).
            if let sourceURL = URL(string: urlString), !isLocalRelay(sourceURL) {
                FeedService.shared.injectExternalEvent(eventDict, eventId: event.id)
            }

            // Early dedup for replaceable events (kind 3 contact lists, etc.)
            // that flood on every re-subscription. Skip before any expensive processing.
            let replaceableKinds: Set<Int> = [3]
            if replaceableKinds.contains(event.kind) && hasSeen(event.id) {
                return
            }

            if event.kind == 0 {
                let content = event.content
                let pubkey = event.pubkey
                let createdAt = event.created_at
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    let existing = self.profileWrites.current(pubkey, stored: self.profiles)
                    if let result = ProfileRepository.parseMetadataContent(content, pubkey: pubkey, existingProfile: existing, createdAt: createdAt),
                       result.changed {
                        self.queueProfileWrite(result.profile)
                    }
                }
                return
            }

            if event.kind == 10002 {
                let parsed = ProfileRepository.parseRelayListTags(event.tags)
                let pubkey = event.pubkey
                let createdAt = event.created_at
                // The account's own write relays here decide whether a list edit
                // knows the newest copy (ownListRelays), and the cache is saved to
                // disk: a relay can serve any event under any author, so an
                // unsigned list is dropped, and its date can't block the real one
                // (Tron #1467). Checked here, off the main thread, as for 10063.
                let signed = NostrEventVerifier.isValid(eventDict)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.relaysInFlight.remove(pubkey)
                    guard signed else { return }
                    self.applyRelayList(parsed, pubkey: pubkey, createdAt: createdAt)
                }
                return
            }

            if event.kind == 10050 {
                let dmRelays = ProfileRepository.parseDMRelayListTags(event.tags)
                let pubkey = event.pubkey
                let createdAt = event.created_at
                // Settings > Relays falls back to this cache for the owner's
                // DM inbox, and Save can publish it: unsigned or older copies
                // are dropped, as for 10002 (M1, Tron #2741). Checked off main.
                let signed = NostrEventVerifier.isValid(eventDict)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.dmRelaysInFlight.remove(pubkey)
                    // Someone else's saved list keeps its date across launches, so an
                    // older copy can't replace it after a restart (DMRelayRefresh rule 4).
                    let held = self.dmRelayListCreatedAt[pubkey] ?? DMRelayListDates.shared.listDate(pubkey)
                    guard RelayDraft.keepsDMList(signed: signed, createdAt: createdAt, than: held) else { return }
                    let before = self.dmRelayLists[pubkey]
                    self.dmRelayListCreatedAt[pubkey] = createdAt
                    self.dmRelayLists[pubkey] = RelayDraft.heldDMs(afterSigned: dmRelays)
                    DMRelayListDates.shared.filed(pubkey, date: createdAt, relays: dmRelays, over: before)
                    self.saveProfilesThrottled()
                }
                return
            }

            if event.kind == 10063 {
                let servers = ProfileRepository.parseServerListTags(event.tags)
                let pubkey = event.pubkey
                let createdAt = event.created_at, eventId = event.id
                // This list picks the mesh node a photo is read from: a relay can
                // serve any event under any author, so only a signature makes it the
                // author's (Tara's NIP-F1 check). Checked here, off the main thread.
                let signed = NostrEventVerifier.isValid(eventDict)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    // A relay replaying an older list must not undo a newer one:
                    // every phone merges into the list it keeps here.
                    let accepted = self.acceptServerListStamp(pubkey: pubkey, createdAt: createdAt, id: eventId, signedByAuthor: signed)
                    if accepted {
                        if !servers.isEmpty { self.serverLists[pubkey] = servers }
                        self.saveProfilesThrottled()
                    }
                    // No republish from here: a list arriving (it replays at
                    // every launch) never signs a new 10063. Only Save does
                    // (Logen, 2026-10-31).
                }
                return
            }

            if event.kind == 10000 {
                applyOwnMuteList(event)
                return
            }

            // A made-up copy must not take a real zap receipt's id. Your Vault
            // checked its own when it stored them.
            if event.kind == 9735, !(URL(string: urlString).map(isLocalRelay) ?? false),
               !ZapReceiptChecks.ownSignatureHolds(event) { return }

            if !markSeen(event.id) { return }

            var items: [MediaItem] = []

            if event.kind == 1063 {
                // Parse KIND 1063 — NIP-94 file metadata with "url" and "m" (mime) tags
                if let urlTag = event.tags.first(where: { $0.count >= 2 && $0[0] == "url" }),
                   let url = URL(string: urlTag[1]) {
                    let mimeTag = event.tags.first(where: { $0.count >= 2 && $0[0] == "m" })?[1]
                    let mime = mimeTag ?? Self.mimeFromExtension(url)
                    let mediaType = Self.mediaTypeFromMime(mime, url: url)
                    items.append(MediaItem(id: UUID(), url: url, type: mediaType, dateAdded: event.createdAtDate, pubkey: event.pubkey, tags: event.tags, mimeType: mime))
                }
            } else if NoteTagging.contentMediaIsAuthors(kind: event.kind) {
                let urls = extractMediaURLs(from: event.content)
                items = urls.map { url in
                    let mime = Self.mimeFromExtension(url)
                    let mediaType = Self.mediaTypeFromMime(mime, url: url)
                    return MediaItem(id: UUID(), url: url, type: mediaType, dateAdded: event.createdAtDate, pubkey: event.pubkey, tags: event.tags, mimeType: mime)
                }
            }

            // Buffer event instead of dispatching to main thread per-event
            bufferLock.lock()
            eventBuffer.append((event, items))
            bufferLock.unlock()
            scheduleBufferFlush()
        }
    }


    // MARK: - Seen-event dedup (thread-safe)

    /// Atomically records `id`: returns true if it was NOT seen before (and
    /// inserts it), false if already seen. Also trims the set when it grows
    /// large. Replaces the racy contains()/insert() pairs that previously ran on
    /// both the background processing queue and the main thread.
    func markSeen(_ id: String) -> Bool {
        seenLock.lock()
        defer { seenLock.unlock() }
        if seenEventIds.contains(id) { return false }
        seenEventIds.insert(id)
        // Prevent unbounded memory growth — trim oldest entries when large.
        if seenEventIds.count > 50_000 {
            let excess = seenEventIds.count - 40_000
            seenEventIds = Set(seenEventIds.dropFirst(excess))
        }
        return true
    }

    /// Thread-safe membership check.
    private func hasSeen(_ id: String) -> Bool {
        seenLock.lock()
        defer { seenLock.unlock() }
        return seenEventIds.contains(id)
    }

    /// Thread-safe clear (used on account switch).
    func clearSeen() {
        seenLock.lock()
        defer { seenLock.unlock() }
        seenEventIds.removeAll()
    }

    // MARK: - Batched Event Flushing

    private func scheduleBufferFlush() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.bufferFlushTimer == nil else { return }
            self.bufferFlushTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.flushEventBuffer()
                }
            }
        }
    }

    func flushEventBuffer() {
        bufferFlushTimer?.invalidate()
        bufferFlushTimer = nil

        bufferLock.lock()
        let batch = eventBuffer
        eventBuffer.removeAll()
        bufferLock.unlock()

        guard !batch.isEmpty else { return }

        var newEvents: [NostrEvent] = []
        for (event, items) in batch {
            newEvents.append(event)
            if !items.isEmpty {
                noteMedia.append(contentsOf: items)
            }
        }

        // The batch merged into the held list in order (OrderedMerge), built
        // locally and published once: appending and re-sorting up to
        // `maxEvents` rows on main published twice per flush.
        var merged = OrderedMerge.inserting(newEvents, into: events, by: { $0.created_at > $1.created_at })
        if merged.count > Self.maxEvents {
            merged.removeLast(merged.count - Self.maxEvents)
        }
        // Bound the heavy long-form bodies independently of the overall ceiling. `events`
        // is sorted newest→oldest, so this keeps the newest `maxLongFormEvents` articles
        // in full and drops older ones, without touching the lightweight bulk.
        let longFormCount = merged.reduce(0) { $0 + ($1.kind == 30023 ? 1 : 0) }
        if longFormCount > Self.maxLongFormEvents {
            var kept = 0
            merged = merged.filter { event in
                guard event.kind == 30023 else { return true }
                kept += 1
                return kept <= Self.maxLongFormEvents
            }
        }
        events = merged
        if noteMedia.count > Self.maxNoteMedia {
            noteMedia.sort(by: { $0.dateAdded > $1.dateAdded })
            noteMedia = Array(noteMedia.prefix(Self.maxNoteMedia))
        }
        eventUpdateSubject.send()
    }

    /// Inject an externally-received event into the shared events array.
    /// Used by FeedService to forward zap receipts (Kind 9735) so the Viewer can display them.
    func injectEvent(_ event: NostrEvent) {
        guard markSeen(event.id) else { return }
        bufferLock.lock()
        eventBuffer.append((event, []))
        bufferLock.unlock()
        scheduleBufferFlush()
    }

    static func mimeFromExtension(_ url: URL) -> String? {
        EventPublisher.mimeFromExtension(url)
    }

    nonisolated static func mediaTypeFromMime(_ mime: String?, url: URL) -> MediaItem.MediaType {
        EventPublisher.mediaTypeFromMime(mime, url: url)
    }

    func extractMediaURLs(from content: String) -> [URL] {
        guard let regex = SupportedMediaFormats.mediaURLRegex else { return [] }
        let nsString = content as NSString
        let results = regex.matches(in: content, options: [], range: NSRange(location: 0, length: nsString.length))

        var urls: [URL] = []
        for result in results {
            let urlString = nsString.substring(with: result.range)
            if let url = URL(string: urlString), SupportedMediaFormats.isMediaURL(url) {
                urls.append(url)
            }
        }

        return urls.compactMap(NoteMediaURL.normalized)
    }
}

// MARK: - NIP-42 on feed and post sockets (A-O9)

extension NostrService {
    /// Gives `RelayAuthResponder` the active account, its own relay lists and
    /// its signer (Relays page plan A-O9), and keeps them current. Own lists
    /// = Your relays (read and write, with your Vaults) and Messages (the DM
    /// inbox list), from the config: it takes a relay list from the network
    /// only once its signature checks out (`applyRelayList`, 10050 in
    /// `processEvent`). Look-up relays, other people's relays and this
    /// device's loopback relay (the Vault signs in as the owner on its own)
    /// are never signed in to.
    func installRelayAuth() {
        RelayAuthResponder.shared.install { url, challenge, account in
            await NostrService.shared.signRelayAuth(url: url, challenge: challenge, as: account)
        }
        RelayAuthResponder.shared.update(Self.relayAuthPolicy())
        relayAuthCancellable = ConfigService.shared.$config
            .receive(on: DispatchQueue.main)
            .map { _ in Self.relayAuthPolicy() }
            .removeDuplicates()
            .sink { RelayAuthResponder.shared.update($0) }
    }

    static func relayAuthPolicy() -> RelayAuthResponder.Policy {
        let config = ConfigService.shared.config
        let own = (config.activeFeedRelays + config.activeBlastrRelays + config.dmInboxRelays)
            .filter { !isLoopbackRelay($0) }
            .map(RelayStatusBook.key)
            .filter { !$0.isEmpty }
        let readOnly = FeedService.activeAccountIsReadOnly
        let account = ConfigService.shared.activeAccountHexPubkey
        return RelayAuthResponder.Policy(
            account: account,
            // Group relays count as your own (groups A2): those of the groups
            // in your kind 10009 or joined here, and of a join you asked for.
            ownKeys: Set(own).union(GroupRelayKeys.current(for: account)),
            // A read-only npub reports "local" with no key: it never signs.
            signsSilently: config.activeSigningMode() == "local" && !readOnly,
            canSign: !readOnly)
    }

    /// A kind 22242 for `url`, signed as `account` and checked before it
    /// goes out: this kind, this account, a valid signature, this challenge
    /// and this relay. Nil when the signer won't sign or the active account
    /// is no longer `account` (proving the wrong identity would tie two
    /// accounts together for the relay).
    func signRelayAuth(url: String, challenge: String, as account: String) async -> (id: String, message: String)? {
        guard !account.isEmpty, activeHexPubkey == account else { return nil }
        let tags = [["relay", url], ["challenge", challenge]]
        guard let auth = await signEventAsync(kind: 22242, content: "", tags: tags),
              activeHexPubkey == account, auth.kind == 22242, auth.pubkey == account,
              auth.tags.contains(["relay", url]), auth.tags.contains(["challenge", challenge]) else { return nil }
        let dict: [String: Any] = ["id": auth.id, "pubkey": auth.pubkey, "created_at": auth.created_at,
                                   "kind": auth.kind, "tags": auth.tags, "content": auth.content, "sig": auth.sig]
        guard NostrEventVerifier.isValid(dict),
              let data = try? JSONSerialization.data(withJSONObject: ["AUTH", dict] as [Any]),
              let message = String(data: data, encoding: .utf8) else { return nil }
        return (auth.id, message)
    }
}
