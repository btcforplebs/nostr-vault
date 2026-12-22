import Foundation
import Combine

extension DMService {
    /// Fetch DMs from the user's known external relays (the Read relays, then
    /// the DM inbox) to catch any gift wraps not yet imported by the Go relay.
    func fetchFromExternalRelays() {
        let ownPubkey = loadedAccountPubkey
        guard !ownPubkey.isEmpty else { return }
        // A fetch is still running (each relay stays open up to 15 s). The
        // app's foreground ran this twice, 3 s apart: refresh(), then
        // syncOnForeground() before the first had stamped its time.
        guard externalClients.isEmpty else { return }
        backfillSentCopiesIfNeeded()

        let generation = self.switchGeneration
        externalCatchUp = DMCatchUp(account: ownPubkey, startedAt: Int64(Date().timeIntervalSince1970))

        // Your DM inbox relays first: that is where DMs to you (and your
        // sent copies from other devices) are published. The feed's read
        // relays used to come first, and a long feed list pushed the DM
        // relays past the cap.
        let ownGroups = ownReadRelayGroups(ownPubkey)
        // Counterpart DM relays: messages to us are published there.
        let counterpartRelays = conversations.flatMap { NostrService.shared.dmRelayLists[$0.id] ?? [] }
        let ownRelayKeys = Set(ownGroups.joined().map(DMReadAuth.relayKey))
        let relays = DMReadAuth.fetchRelays(ownGroups + [counterpartRelays], cap: 15)

        #if DEBUG
        print("🌐 Fetching DMs from \(relays.count) external relays...")
        #endif

        for urlStr in relays {
            guard let url = URL(string: urlStr) else { continue }
            let own = DMReadAuth.mayAuth(urlStr, own: ownRelayKeys)
            if own, let kept = takeSignedInRead(url: urlStr, account: ownPubkey) {
                readAgain(on: kept.client, auth: kept.auth, url: url, generation: generation)
            } else {
                dialExternalRead(url: url, urlStr: urlStr, own: own, account: ownPubkey, generation: generation)
            }
        }
        // Signed-in reads of relays this fetch no longer reads.
        closeSignedInReads()
    }

    /// Your own relays the DM read uses, DM inbox relays first. Only these
    /// may get a sign-in (`DMReadAuth.mayAuth`).
    private func ownReadRelayGroups(_ ownPubkey: String) -> [[String]] {
        let ownDMRelays = (NostrService.shared.dmRelayLists[ownPubkey] ?? [])
            .filter { !NostrService.isLoopbackRelay($0) }
        // Your general (kind 10002) read relays: builds before the DM inbox
        // list sent your own copies there when that list happened to be
        // found first, so this is where those messages are.
        let ownReadRelays = (NostrService.shared.relayLists[ownPubkey] ?? [])
            .filter { !NostrService.isLoopbackRelay($0) }
        return [ownDMInboxRelays(), ownDMRelays, ConfigService.shared.config.readRelays, ownReadRelays]
    }

    /// Reads on a connection an earlier fetch signed in, if it still answers.
    private func readAgain(on client: WebSocketClient, auth: DMReadAuthLink, url: URL, generation: UInt64) {
        externalClients.append(client)
        client.probeAlive { [weak self] alive in
            DispatchQueue.main.async {
                guard let self, self.switchGeneration == generation else { return }
                if alive {
                    self.sendExternalReads(client: client, auth: auth)
                    self.retireExternalRead(client, auth: auth, after: 8)
                } else {
                    // Dial first: an empty list would end the fetch.
                    self.dialExternalRead(url: url, urlStr: auth.url, own: true, account: auth.account, generation: generation)
                    client.disconnect()
                    self.externalClients.removeAll { $0 === client }
                }
            }
        }
    }

    private func dialExternalRead(url: URL, urlStr: String, own: Bool, account: String, generation: UInt64) {
        let client = WebSocketClient()
        client.isTemporary = true
        externalClients.append(client)
        let auth = readAuthLink(url: urlStr, account: account, own: own, client: client, generation: generation)
        observeExternalRead(client, auth: auth, generation: generation)

        client.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak client] state in
                guard let self = self, let client = client else { return }
                guard self.switchGeneration == generation else {
                    client.disconnect()
                    return
                }
                if state == .connected {
                    auth.connected = true
                    self.sendExternalReads(client: client, auth: auth)
                    self.retireExternalRead(client, auth: auth, after: 8)
                }
            }
            .store(in: &cancellables)

        // A relay that never connects (or errors) used to stay in
        // externalClients forever: the cleanup above only runs after a
        // connect, so the list never emptied and the fetch timestamp
        // never advanced — every later fetch reused a days-old window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.externalClients.contains(where: { $0 === client }) else { return }
            // Connected late and reading (or AUTHing): its own timer above ends it.
            guard !auth.connected else { return }
            client.disconnect()
            self.externalReadEnded(client)
        }

        client.connect(url: url)
    }

    /// Hands the relay's frames to the DM path for as long as the connection
    /// is open, over every fetch that reads on it.
    private func observeExternalRead(_ client: WebSocketClient, auth: DMReadAuthLink, generation: UInt64) {
        let account = auth.account
        client.messageSubject
            .receive(on: processingQueue)
            .sink { [weak self, weak client] message in
                guard let self = self, let client else { return }
                // Discard if account switched since this fetch started
                DispatchQueue.main.async {
                    guard self.switchGeneration == generation else { return }
                    let frame = self.routeExternalFrame(message, auth: auth, client: client, forAccount: account)
                    guard let frame, frame.0 == "EOSE" else { return }
                    if self.externalCatchUp?.account == account {
                        self.externalCatchUp?.relayFinished()
                    }
                    if account == self.loadedAccountPubkey, let subId = frame.1[safe: 1] as? String,
                       auth.read?.finished(by: subId) == true, let read = auth.read {
                        DMRelayMark.save(read.startedAt, account: account, relay: auth.url)
                    }
                }
            }
            .store(in: &cancellables)
        client.$connectionState
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak client] state in
                guard let self, let client, state == .error || state == .disconnected else { return }
                self.signedInReadLost(client)
            }
            .store(in: &cancellables)
    }

    private func sendExternalReads(client: WebSocketClient, auth: DMReadAuthLink) {
        let ownPubkey = auth.account
        let startedAt = Int64(Date().timeIntervalSince1970)
        // Nil: this relay never finished a read, ask for everything once.
        let since = DMRelayMark.since(mark: DMRelayMark.mark(account: ownPubkey, relay: auth.url))

        // NIP-17 gift wraps, asked for further back (`DMRelayMark.wrapBackdate`).
        var nip17Filter: [String: Any] = [
            "kinds": [1059],
            "#p": [ownPubkey],
            "limit": 500
        ]
        if let since { nip17Filter["since"] = since.wraps }
        let wraps = sendReadREQ(prefix: "ext-nip17-", filter: nip17Filter, client: client, auth: auth)

        // NIP-04 legacy DMs (received)
        var nip04FilterReceived: [String: Any] = [
            "kinds": [4],
            "#p": [ownPubkey],
            "limit": 500
        ]
        if let since { nip04FilterReceived["since"] = since.nip04 }
        let received = sendReadREQ(prefix: "ext-nip04-in-", filter: nip04FilterReceived, client: client, auth: auth)

        // NIP-04 legacy DMs (sent)
        var nip04FilterSent: [String: Any] = [
            "kinds": [4],
            "authors": [ownPubkey],
            "limit": 500
        ]
        if let since { nip04FilterSent["since"] = since.nip04 }
        let sent = sendReadREQ(prefix: "ext-nip04-out-", filter: nip04FilterSent, client: client, auth: auth)

        let subIds = [wraps, received, sent].compactMap { $0 }
        auth.read = subIds.count == 3 ? DMRelayRead(startedAt: startedAt, subIds: subIds) : nil
    }

    /// Ends the read after `delay`. A relay that asked for AUTH gets longer
    /// (`DMReadAuthLink.mayExtend`): a remote signer signs over its own relay,
    /// and the re-sent REQ still has to be answered.
    private func retireExternalRead(_ client: WebSocketClient, auth: DMReadAuthLink, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if auth.mayExtend() {
                self.retireExternalRead(client, auth: auth, after: 10)
                return
            }
            self.endExternalRead(client, auth: auth)
            self.externalReadEnded(client)
        }
    }

    private func externalReadEnded(_ client: WebSocketClient) {
        externalClients.removeAll { $0 === client }
        // Update timestamp and tear down injection clients when the last external client is done
        if externalClients.isEmpty {
            finishExternalCatchUp()
            disconnectInjectionClients()
        }
    }

    /// The last relay of a fetch is done: move that account's mark, if any
    /// relay finished answering (`DMCatchUp`).
    private func finishExternalCatchUp() {
        guard let run = externalCatchUp else { return }
        externalCatchUp = nil
        let key = DMCatchUp.key(account: run.account)
        let previous = Int64(UserDefaults.standard.integer(forKey: key))
        let next = run.nextMark(previous: previous)
        if next != previous { UserDefaults.standard.set(Int(next), forKey: key) }
    }

    private func backfillSentCopiesIfNeeded() {
        let ownPubkey = loadedAccountPubkey
        // v2: v1 ran before the read answered AUTH, so wraps kept only on
        // relays that hand them out after AUTH (damus, nostr.wine) were never
        // fetched. One more all-time catch-up picks them up.
        let key = "dm.sentCopyBackfill.v2.\(ownPubkey)"
        guard !ownPubkey.isEmpty, !backfillRunning, !UserDefaults.standard.bool(forKey: key) else { return }
        backfillRunning = true
        let generation = switchGeneration

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.backfillRunning = false }
            let fresh = await NostrService.shared.fetchNewestReplaceable(kind: 10002, for: ownPubkey, alsoAsk: self.ownDMInboxRelays())
            guard self.switchGeneration == generation else { return }
            var relays: [String] = []
            if let fresh {
                let parsed = ProfileRepository.parseRelayListTags(fresh.tags)
                relays += parsed.inbox + parsed.write
            }
            relays += NostrService.shared.relayLists[ownPubkey] ?? []
            relays += self.ownDMInboxRelays()
            var seen = Set<String>()
            relays = relays
                .map { HavenConfig.normalizedRelayURL($0) }
                .filter { !$0.isEmpty && !NostrService.isLoopbackRelay($0) && seen.insert($0.lowercased()).inserted }
            #if DEBUG
            print("🧺 DM sent-copy catch-up from \(relays.count) relays (fresh 10002: \(fresh != nil))")
            #endif

            await withTaskGroup(of: Void.self) { group in
                for urlStr in relays {
                    guard let url = URL(string: urlStr) else { continue }
                    group.addTask { @MainActor in
                        await self.backfillFetch(url: url, ownPubkey: ownPubkey, generation: generation)
                    }
                }
            }
            guard self.switchGeneration == generation, fresh != nil else { return }
            UserDefaults.standard.set(true, forKey: key)
        }
    }

    /// Asks one relay for every gift wrap addressed to you, no time window,
    /// and hands each to the normal external-message path (which shows it
    /// and stores it in the local relay). Returns at EOSE or after 12s.
    @MainActor
    private func backfillFetch(url: URL, ownPubkey: String, generation: UInt64) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let client = WebSocketClient()
            client.isTemporary = true
            var subs = Set<AnyCancellable>()
            var finished = false
            // Every relay here is your own (10002 + DM inbox).
            let auth = readAuthLink(url: url.absoluteString, account: ownPubkey, own: true, client: client, generation: generation)
            func finish() {
                guard !finished else { return }
                finished = true
                subs.removeAll()
                // Every caller is on the main queue.
                MainActor.assumeIsolated {
                    self.endExternalRead(client, auth: auth)
                    // Kept for the next fetch, which reads its frames here.
                    if auth.kept != nil { self.observeExternalRead(client, auth: auth, generation: generation) }
                }
                continuation.resume()
            }
            client.messageSubject
                .receive(on: DispatchQueue.main)
                .sink { [weak self] message in
                    guard let self, !finished, self.switchGeneration == generation else { return }
                    guard let (type, _) = self.routeExternalFrame(message, auth: auth, client: client, forAccount: ownPubkey) else { return }
                    // A CLOSED being answered with AUTH isn't the end: the
                    // REQ goes again once the relay lets us in. Nor is one
                    // that came before the relay's challenge: the 12 s timer
                    // ends that wait, so the v2 pass isn't spent without AUTH.
                    if type == "EOSE" || (type == "CLOSED" && !auth.state.isAuthenticating
                                          && !auth.state.isAwaitingChallenge && !auth.resentRecently) {
                        // Let queued EVENTs drain through the sink first.
                        DispatchQueue.main.async { finish() }
                    }
                }
                .store(in: &subs)
            client.$connectionState
                .receive(on: DispatchQueue.main)
                .sink { state in
                    if state == .connected {
                        auth.connected = true
                        self.sendReadREQ(prefix: "bf-", filter: ["kinds": [1059], "#p": [ownPubkey], "limit": 1000], client: client, auth: auth)
                    } else if case .error = state {
                        finish()
                    }
                }
                .store(in: &subs)
            // 12 s, and 10 s more once when the relay asked for AUTH.
            func timeout(after delay: TimeInterval) {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if auth.mayExtend() { timeout(after: 10) } else { finish() }
                }
            }
            timeout(after: 12)
            client.connect(url: url)
        }
    }

    /// Relays whose DM-read AUTH failed this app session ("account|url"):
    /// refused, closed again after AUTH, or the signer didn't sign. They are
    /// read without AUTH from then on, so a remote signer is asked at most
    /// once per relay per connection and never again after a failure.
    static var readAuthGivenUp = Set<String>()

    /// Open DM-read connections by "account|relay key", for "Sign in now".
    static let openReadAuthLinks = NSMapTable<NSString, DMReadAuthLink>.strongToWeakObjects()

    func readAuthLink(url: String, account: String, own: Bool, client: WebSocketClient, generation: UInt64) -> DMReadAuthLink {
        let mayAuth = own && !Self.readAuthGivenUp.contains("\(account)|\(url)")
        // Only a key in the app signs by itself. A bunker waits for the
        // relay page's "Sign in now" (Logen 11-30): its tap is used here once.
        let policy = RelayAuthResponder.shared.currentPolicy
        let auto = (policy.account == account && policy.signsSilently)
            || (mayAuth && RelayAuthResponder.shared.takeDMReadAllowance(account: account, url: url))
        let link = DMReadAuthLink(url: url, account: account, mayAuth: mayAuth, auto: auto)
        link.client = client
        link.generation = generation
        Self.openReadAuthLinks.setObject(link, forKey: Self.openKey(account: account, url: url))
        return link
    }

    private static func openKey(account: String, url: String) -> NSString {
        "\(account)|\(RelayStatusBook.key(url))" as NSString
    }

    /// The relay page's "Sign in now" for a relay the DM read was asked to
    /// sign in to: sign the open read that waits, else read that relay now
    /// (the tap's allowance signs that read), even while a fetch waits on
    /// another relay's signer.
    func signInDMReadNow(url: String, account: String) {
        guard account == loadedAccountPubkey, !account.isEmpty else { return }
        let key = RelayStatusBook.key(url)
        Self.readAuthGivenUp = Self.readAuthGivenUp.filter {
            !($0.hasPrefix("\(account)|") && RelayStatusBook.key(String($0.dropFirst(account.count + 1))) == key)
        }
        if let link = Self.openReadAuthLinks.object(forKey: Self.openKey(account: account, url: url)),
           let client = link.client, link.generation == switchGeneration,
           client.connectionState == .connected || client.connectionState == .connecting {
            if link.state.maySignManually {
                if RelayAuthResponder.shared.takeDMReadAllowance(account: account, url: url) {
                    apply(link.state.signManually(), auth: link, client: client)
                }
                return
            }
            // Still dialling, or the relay hasn't asked yet: `.ask` takes the tap.
            if link.state.mayStillAsk { return }
            // Signing or signed in already.
            if link.state.isAuthenticating || link.state.isSignedIn {
                _ = RelayAuthResponder.shared.takeDMReadAllowance(account: account, url: url)
                return
            }
        }
        if externalClients.isEmpty {
            fetchFromExternalRelays()
        } else if let relay = ownReadRelayGroups(account).joined().first(where: { RelayStatusBook.key($0) == key }),
                  let relayURL = URL(string: relay) {
            dialExternalRead(url: relayURL, urlStr: relay, own: true, account: account, generation: switchGeneration)
        }
    }

    /// Sends a REQ and remembers it, so it can be sent again after AUTH.
    /// Returns its sub id.
    @discardableResult
    func sendReadREQ(prefix: String, filter: [String: Any], client: WebSocketClient, auth: DMReadAuthLink) -> String? {
        let subId = "\(prefix)\(UUID().uuidString.prefix(6))"
        let req = ["REQ", subId, filter] as [Any]
        guard let data = try? JSONSerialization.data(withJSONObject: req),
              let str = String(data: data, encoding: .utf8) else { return nil }
        auth.state.sent(subId: subId, req: str)
        client.send(text: str)
        return subId
    }

    /// EVENTs go to the DM path; AUTH, CLOSED and OK to the read's NIP-42
    /// answer. Returns the frame's type (nil when it isn't one).
    @discardableResult
    func routeExternalFrame(_ message: String, auth: DMReadAuthLink, client: WebSocketClient, forAccount account: String) -> (String, [Any])? {
        if message.hasPrefix("[\"EVENT\"") {
            processExternalMessage(message, forAccount: account)
            return ("EVENT", [])
        }
        guard let (type, json) = RelayFrame.parse(message) else { return nil }
        if type == "EVENT" {
            processExternalMessage(message, forAccount: account)
            return (type, json)
        }
        guard account == loadedAccountPubkey else { return (type, json) }
        apply(auth.state.receive(type: type, json: json), auth: auth, client: client)
        return (type, json)
    }

    private func apply(_ step: DMReadAuth.Step, auth: DMReadAuthLink, client: WebSocketClient) {
        RelayStatusRecorder.shared.dmReadAuth(auth.url, step)
        switch step {
        case .none:
            break
        case .ask:
            // Tapped while this connection was still dialling.
            if auth.state.maySignManually,
               RelayAuthResponder.shared.takeDMReadAllowance(account: auth.account, url: auth.url) {
                apply(auth.state.signManually(), auth: auth, client: client)
                return
            }
            // Bunker: no request by itself. The relay page's "Sign in now" comes back here.
            RelayAuthResponder.shared.dmReadAsked(account: auth.account, url: auth.url) { url, account in
                Task { @MainActor in DMService.shared.signInDMReadNow(url: url, account: account) }
            }
        case .sign(let challenge):
            // A bunker is never asked from the background. Not a failure (a
            // failure gives the relay up for the session): this fetch just
            // reads what needs no AUTH, and the relay page offers the tap again.
            guard mayAskActiveSigner else {
                auth.state.signNotAsked()
                apply(.ask, auth: auth, client: client)
                return
            }
            let generation = switchGeneration
            Task { @MainActor [weak self] in
                guard let self else { return }
                let signed = self.switchGeneration == generation
                    ? await self.signRelayAuth(url: auth.url, challenge: challenge, as: auth.account)
                    : nil
                guard let signed else {
                    self.apply(auth.state.signFailed(), auth: auth, client: client)
                    return
                }
                auth.state.authSent(id: signed.id)
                client.send(text: signed.message)
            }
        case .resend(let reqs):
            #if DEBUG
            print("🔐 DM read AUTH accepted by \(auth.url): asking again (\(reqs.count))")
            #endif
            auth.resentAt = Date()
            for req in reqs { client.send(text: req) }
        case .giveUp(let why):
            #if DEBUG
            print("🔐 DM read AUTH given up for \(auth.url): \(why)")
            #endif
            Self.readAuthGivenUp.insert("\(auth.account)|\(auth.url)")
        case .signInEnded:
            client.disconnect()
        }
    }

    /// Handles messages from external relay fetch (both NIP-17 and NIP-04)
    private func processExternalMessage(_ message: String, forAccount accountPubkey: String) {
        // Verify this message is still for the currently loaded account
        guard accountPubkey == loadedAccountPubkey else { return }

        guard let data = message.data(using: .utf8) else { return }

        do {
            guard let json = try JSONSerialization.jsonObject(with: data) as? [Any],
                  json.count >= 2,
                  let type = json.first as? String else {
                return
            }

            if type == "EVENT",
               let eventData = json[safe: 2] as? [String: Any],
               let eventJSON = try? JSONSerialization.data(withJSONObject: eventData),
               let event = try? JSONDecoder().decode(NostrEvent.self, from: eventJSON) {
                // Unsigned or forged: neither show it nor store it locally.
                guard Self.isAuthentic(event) else { return }

                // Process the DM for display
                if event.kind == 1059 {
                    self.handleIncomingGiftWrap(event)
                } else if event.kind == 4 {
                    self.handleIncomingNIP04(event)
                }

                // Also inject the raw event into the local relay so it persists
                // across app restarts and syncs to other devices via the Go relay.
                self.injectExternalDmIntoLocalRelay(eventData, eventId: event.id, kind: event.kind)
            }
        } catch {
            #if DEBUG
            print("❌ Failed to process external message: \(error)")
            #endif
        }
    }
}

/// One DM-reading connection's NIP-42 state, shared by its sink and timers.
@MainActor
final class DMReadAuthLink {
    let url: String
    let account: String
    var state: DMReadAuth
    weak var client: WebSocketClient?
    /// The `switchGeneration` it was dialled in.
    var generation: UInt64 = 0
    var connected = false
    /// The read under way, for this relay's mark.
    var read: DMRelayRead?
    /// The connection, held while it is kept for the next fetch.
    var kept: WebSocketClient?
    var resentAt: Date?
    private var extended = false
    private var signerWaits = 0
    /// A signer that hasn't answered by then has timed out (90 s).
    private static let maxSignerWaits = 9

    init(url: String, account: String, mayAuth: Bool, auto: Bool = true) {
        self.url = url
        self.account = account
        self.state = DMReadAuth(mayAuth: mayAuth, auto: auto)
    }

    var resentRecently: Bool { resentAt.map { Date().timeIntervalSince($0) < 8 } ?? false }

    /// Another fetch reads on this signed-in connection.
    func beginReuse() {
        state.beginReuse()
        extended = false
        resentAt = nil
    }

    /// The caller keeps the connection open 10 s longer: while the signer
    /// hasn't answered (closing would waste its signature and the next
    /// connection would need another), and once more when an AUTH or its
    /// re-sent REQ is waiting on the relay.
    func mayExtend() -> Bool {
        if state.isSigning, signerWaits < Self.maxSignerWaits {
            signerWaits += 1
            return true
        }
        guard !extended, state.isAuthenticating || resentRecently else { return false }
        extended = true
        return true
    }
}
