import Foundation
import Combine

extension DMService {
    /// The relays a message to `pubkey` goes to (DMSendRelays: their
    /// message inbox, else their relay list's inbox, else your write relays;
    /// at most 3, public relays only). An unknown message inbox is fetched and
    /// waited on first: a general (kind 10002) list is only a fallback for
    /// someone who has published no DM list, so it must not win just
    /// because it arrived first.
    ///
    /// The whole wait is capped at `DMRelayWait.cap` from `deadline`'s start,
    /// whatever the engine does: a room send asks for every member at once
    /// (`askRecipientRelayLists`) and hands each lookup its answer and the
    /// one shared deadline.
    ///
    /// A saved list is used at once only if it was checked within 24 hours;
    /// an older or undated one is looked up first, 3 s at most (DMRelayRefresh
    /// rule 1, issue 4529). `refreshed`: the caller already did that for
    /// every member at once.
    func fetchRecipientDMRelays(_ pubkey: String, asked: Bool? = nil,
                                deadline: Date = Date().addingTimeInterval(DMRelayWait.cap),
                                refreshed: Bool = false) async -> [String] {
        let nostr = NostrService.shared
        if !refreshed { await DMRelayListDates.shared.refreshStale([pubkey]) }
        let known = DMSendRelays.theirs(nostr.dmRelayLists[pubkey] ?? [])
        if !known.isEmpty { return known }

        // The engine's directory answers once, batched and stored (lane
        // A-L). Unless it filed everything, poll for the DM relay list
        // until the deadline, as the old lookup did.
        var answered: Bool
        if let asked { answered = asked } else { answered = await askRecipientRelayLists([pubkey], deadline: deadline) }
        while !answered, DMRelayWait.remaining(until: deadline) > 0 {
            try? await Task.sleep(nanoseconds: UInt64(min(0.5, DMRelayWait.remaining(until: deadline)) * 1_000_000_000))
            if !DMSendRelays.theirs(nostr.dmRelayLists[pubkey] ?? []).isEmpty { answered = true }
        }

        let picked = DMSendRelays.pick(dmInbox: nostr.dmRelayLists[pubkey], inbox: nostr.relayLists[pubkey],
                                       ownWrite: ConfigService.shared.config.writeRelays)
        #if DEBUG
        print("📋 DM relays for \(pubkey.prefix(8)): \(picked)")
        #endif
        return picked
    }

    /// Asks for `pubkeys`' relay lists in one call and waits for the answer,
    /// at most until `deadline`. true = all filed, nothing else on its way;
    /// false = still coming (the caller polls) or the deadline won. The
    /// engine call can't be cancelled, so it and the deadline race through
    /// EngineOnce; a late answer still files its lists.
    func askRecipientRelayLists(_ pubkeys: [String], deadline: Date) async -> Bool {
        let nostr = NostrService.shared
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let once = EngineOnce(cont)
            nostr.relayListsFor(pubkeys) { once.resume($0) }
            let wait = DMRelayWait.remaining(until: deadline)
            Task.detached {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                once.resume(false)
            }
        }
    }

    /// Publishes an event to the local /chat relay.
    /// Reuses the persistent inboxClient when connected (zero latency).
    /// Falls back to the injection client pattern (queues + sends on connect).
    func publishToInbox(_ event: NostrEvent) {
        let eventDict = eventToDict(event)

        // Fast path: reuse the already-connected persistent inbox client
        if let client = inboxClient, client.connectionState == .connected {
            sendEventToClient(client, eventDict)
            return
        }

        // Fallback: queue via injection client (sends on connect)
        injectViaChatClient(eventDict)
    }

    func eventToDict(_ event: NostrEvent) -> [String: Any] {
        return [
            "id": event.id,
            "pubkey": event.pubkey,
            "created_at": event.created_at,
            "kind": event.kind,
            "tags": event.tags,
            "content": event.content,
            "sig": event.sig
        ]
    }

    /// Fire-and-forget publish to an external relay.
    /// Connects, sends EVENT, and disconnects after a short flush window.
    /// Does NOT block the caller — errors are logged but not propagated.
    /// This account's DM inbox list, minus loopback entries. For the owner
    /// that is the published list — the Haven inbox (Mac relay) first. Other
    /// accounts use their own DM relays (#3939: they used the owner's), or
    /// their last published kind 10050 seen: the owner's Haven inbox only
    /// takes DMs addressed to the owner.
    func ownDMInboxRelays() -> [String] {
        let account = loadedAccountPubkey
        let list = ConfigService.shared.config.dmInboxRelays(for: account, cached: NostrService.shared.dmRelayLists[account])
        return list.filter { !NostrService.isLoopbackRelay($0) }
    }

    /// Someone else's relay gets a sign-in only for the standard words, as
    /// before; the loose ones are read for your own.
    nonisolated static func asksToSignIn(_ note: String, own: Bool) -> Bool {
        own ? AuthRequired.asks(note) : AuthRequired.first(note)
    }

    /// Publishes to a relay that may require NIP-42 AUTH before it accepts a
    /// write. A Haven inbox (the Mac relay) does: it rejects the event with
    /// "auth-required" until the owner authenticates, and the plain
    /// fire-and-forget publish never noticed. Here an auth-required rejection
    /// is answered with AUTH — signed by the account that is sending, never
    /// the owner on another account's behalf, which would tie the two
    /// accounts together for the relay — and the event is sent once more. Relays that need no AUTH accept it on
    /// the first try. Logs the outcome and hands it to `onResult` (accepted,
    /// the relay's note) once; never blocks the caller.
    /// `sender` is the account that wrote it (default: the loaded one); AUTH is
    /// only ever signed as that account (signRelayAuth refuses otherwise).
    func publishAuthenticated(_ event: NostrEvent, url: String, sender: String? = nil,
                              onResult: ((Bool, String) -> Void)? = nil) {
        guard let urlObj = URL(string: url) else { onResult?(false, "bad relay address"); return }
        let client = WebSocketClient()
        client.isTemporary = true
        let eventMsg: String? = {
            let msg = ["EVENT", eventToDict(event)] as [Any]
            guard let data = try? JSONSerialization.data(withJSONObject: msg) else { return nil }
            return String(data: data, encoding: .utf8)
        }()
        guard let eventMsg else { onResult?(false, "could not encode the event"); return }

        let sender = sender ?? loadedAccountPubkey
        var challenge: String?
        var authSent = false
        var authEventId: String?
        var done = false
        var subs = Set<AnyCancellable>()
        func finish(_ ok: Bool, _ note: String) {
            guard !done else { return }
            done = true
            #if DEBUG
            print(ok ? "📤 DM wrap \(event.id.prefix(8)) accepted by \(url)" : "⚠️ DM wrap \(event.id.prefix(8)) not stored by \(url): \(note)")
            #endif
            client.disconnect()
            subs.removeAll()
            onResult?(ok, note)
        }

        client.messageSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] message in
                guard let self, !done,
                      let data = message.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
                      let type = json.first as? String else { return }
                switch type {
                case "AUTH":
                    challenge = json[safe: 1] as? String
                case "OK":
                    guard let id = json[safe: 1] as? String else { return }
                    let accepted = (json[safe: 2] as? Bool) ?? false
                    let note = (json[safe: 3] as? String) ?? ""
                    // khatru handles each message on its own goroutine, so a
                    // retry sent right behind the AUTH can be judged before
                    // the AUTH lands. Resend only once the AUTH is accepted.
                    if let authId = authEventId, id == authId {
                        if accepted { client.send(text: eventMsg) } else { finish(false, "AUTH rejected: \(note)") }
                        return
                    }
                    guard id == event.id else { return }
                    if accepted || note.hasPrefix("duplicate") {
                        finish(true, note)
                    } else if Self.asksToSignIn(note, own: RelayAuthResponder.shared.isOwnRelay(url)), !authSent, let challenge {
                        authSent = true
                        Task { @MainActor in
                            guard let (authId, msg) = await self.signRelayAuth(url: url, challenge: challenge, as: sender) else {
                                finish(false, "could not sign AUTH (or account switched)")
                                return
                            }
                            authEventId = authId
                            client.send(text: msg)
                        }
                    } else {
                        finish(false, note)
                    }
                default:
                    break
                }
            }
            .store(in: &subs)

        client.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { state in
                if state == .connected {
                    client.send(text: eventMsg)
                } else if case .error = state {
                    finish(false, "connection failed")
                }
            }
            .store(in: &subs)

        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            finish(false, "timed out")
        }
        client.connect(url: urlObj)
    }

    /// A NIP-42 AUTH message for `url`, signed as `account`: nil when the
    /// signer won't sign, or when the active account is no longer `account`
    /// (signEventAsync signs as the active account, and proving the wrong
    /// identity would tie two accounts together for the relay). Used by
    /// both the authenticated write and the external DM read.
    @MainActor
    func signRelayAuth(url: String, challenge: String, as account: String) async -> (id: String, message: String)? {
        guard !account.isEmpty, NostrService.shared.activeHexPubkey == account else { return nil }
        let tags = [["relay", url], ["challenge", challenge]]
        guard let auth = await NostrService.shared.signEventAsync(kind: 22242, content: "", tags: tags),
              NostrService.shared.activeHexPubkey == account else { return nil }
        let msg = ["AUTH", eventToDict(auth)] as [Any]
        guard let data = try? JSONSerialization.data(withJSONObject: msg),
              let str = String(data: data, encoding: .utf8) else { return nil }
        return (auth.id, str)
    }

    /// Sends `event` to `url` without the caller waiting. The socket stays
    /// open until the relay's OK (10 s cap): nos.lol, primal, nostr.mom and
    /// relay.nostr.net drop an event whose socket closes right after it
    /// (measured 2026-10-25: 0 of 4 kept it, 4 of 4 when the OK was awaited).
    /// `onResult` hears whether the relay took it (a timeout or a failed
    /// connection counts as no).
    func fireAndForgetPublish(_ event: NostrEvent, url: String, onResult: ((Bool) -> Void)? = nil) {
        NostrService.shared.broadcastRawEvent(eventToDict(event), to: [url]) { relay, ok, message in
            #if DEBUG
            if !ok { print("DMService: send to \(relay) not accepted: \(message)") }
            #endif
            onResult?(ok || message.hasPrefix("duplicate"))
        }
    }
}
