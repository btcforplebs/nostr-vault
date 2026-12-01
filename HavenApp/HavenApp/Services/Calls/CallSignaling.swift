import Foundation
import Combine

/// NIP-AC on the wire: listens for kind 21059 wraps addressed to the active
/// account on its own DM inbox relays, and sends call events to the peer's
/// DM relays (and to your own, for "answered elsewhere").
///
/// The local relay is not used: it keeps nothing ephemeral, and ringing must
/// not wait for an import. Sockets sign in with NIP-42 only where
/// `RelayAuthResponder` allows (own relays; a bunker is never prompted).
/// Android twin: CallSignaling.kt. Web twin: src/net/calls/call-watch.js.
@MainActor
final class CallSignaling {
    /// At most this many inbox relays are held open for calls.
    static let relayCap = 4
    /// Wraps opened per minute at most: each may be a signer request.
    static let unwrapsPerMinute = 30

    /// A verified call event for the account this listener was started for.
    var onEvent: ((NIPACEvent) -> Void)?

    private(set) var account = ""
    private var clients: [String: WebSocketClient] = [:]
    private var cancellables: [String: Set<AnyCancellable>] = [:]
    private var reconnectTasks: [String: Task<Void, Never>] = [:]
    private var reconnectAttempts: [String: Int] = [:]
    private var seenWraps: [String] = []
    private var seenWrapSet: Set<String> = []
    private var unwrapTimes: [Date] = []
    private var generation: UInt64 = 0

    // MARK: - Listening

    /// Starts (or restarts, for a new account) the call listener. Starting
    /// again for the same account with the same relays changes nothing.
    func start(account: String, relays: [String]) {
        let relays = Array(relays.filter { !NostrService.isLoopbackRelay($0) }.prefix(Self.relayCap))
        if account == self.account, Set(relays) == Set(clients.keys) { return }
        stop()
        guard !account.isEmpty else { return }
        #if DEBUG
        print("📞 Call listener for \(account.prefix(8)) on \(relays)")
        #endif
        self.account = account
        for url in relays { connect(url) }
    }

    func stop() {
        generation &+= 1
        for task in reconnectTasks.values { task.cancel() }
        reconnectTasks = [:]
        reconnectAttempts = [:]
        cancellables = [:]
        for client in clients.values { client.disconnect() }
        clients = [:]
        account = ""
        seenWraps = []
        seenWrapSet = []
    }

    private func connect(_ url: String) {
        guard let urlObj = URL(string: url) else { return }
        let client = WebSocketClient()
        client.answerRelayAuth()
        clients[url] = client
        let generation = self.generation
        var subs = Set<AnyCancellable>()

        client.messageSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] message in
                guard let self, self.generation == generation else { return }
                self.handleFrame(message)
            }
            .store(in: &subs)

        // `connect` itself reports `.disconnected` before `.connecting`: only a
        // socket that was up (or failed) is redialled, or every dial looked
        // like a drop and the socket was replaced every 5 s.
        var wasConnected = false
        client.$connectionState
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak client] state in
                guard let self, let client, self.generation == generation, self.clients[url] === client else { return }
                switch state {
                case .connected:
                    wasConnected = true
                    self.reconnectAttempts[url] = 0
                    self.subscribe(client)
                case .error:
                    wasConnected = false
                    self.scheduleReconnect(url)
                case .disconnected:
                    guard wasConnected else { return }
                    wasConnected = false
                    self.scheduleReconnect(url)
                default:
                    break
                }
            }
            .store(in: &subs)

        cancellables[url] = subs
        client.connect(url: urlObj)
    }

    private func subscribe(_ client: WebSocketClient) {
        // Only what is new enough to ring: older wraps would be stale anyway.
        let since = Int64(Date().timeIntervalSince1970) - Int64(CallSettings.staleSeconds())
        let filter: [String: Any] = ["kinds": [NIPACWrap.kind], "#p": [account], "since": since]
        guard let data = try? JSONSerialization.data(withJSONObject: ["REQ", "nv-calls", filter] as [Any]) else { return }
        #if DEBUG
        print("📞 Call listener subscribed")
        #endif
        client.send(text: String(decoding: data, as: UTF8.self))
    }

    /// 5 s, 15 s, 60 s, then every 60 s while the listener runs.
    private func scheduleReconnect(_ url: String) {
        guard reconnectTasks[url] == nil, clients[url] != nil else { return }
        let attempt = reconnectAttempts[url, default: 0]
        reconnectAttempts[url] = attempt + 1
        let delay: UInt64 = [5, 15, 60][min(attempt, 2)]
        let generation = self.generation
        reconnectTasks[url] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            guard let self, !Task.isCancelled, self.generation == generation else { return }
            self.reconnectTasks[url] = nil
            self.clients[url]?.disconnect()
            self.cancellables[url] = nil
            self.connect(url)
        }
    }

    // MARK: - Incoming

    private func handleFrame(_ message: String) {
        guard let json = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [Any],
              json.first as? String == "EVENT", json.count >= 3,
              let dict = json[2] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let wrap = try? JSONDecoder().decode(NostrEvent.self, from: data),
              wrap.kind == NIPACWrap.kind,
              wrap.tags.contains(where: { $0.count >= 2 && $0[0] == "p" && $0[1] == account }),
              rememberWrap(wrap.id), mayUnwrap() else { return }
        let account = self.account
        let generation = self.generation
        Task { @MainActor [weak self] in
            guard let inner = await Self.open(wrap, account: account),
                  let self, self.generation == generation, self.account == account,
                  let event = NIPACEvent(id: inner.id, pubkey: inner.pubkey, createdAt: inner.created_at,
                                         kind: inner.kind, tags: inner.tags, content: inner.content) else { return }
            self.onEvent?(event)
        }
    }

    private static func open(_ wrap: NostrEvent, account: String) async -> NostrEvent? {
        guard NostrService.shared.activeHexPubkey == account else { return nil }
        let isNIP46 = ConfigService.shared.config.activeSigningMode() == "nip46"
        let key: String? = isNIP46 ? nil : try? await DMService.shared.activePrivateKey()
        guard isNIP46 || key != nil else { return nil }
        return try? await CallGiftWrap.unwrap(wrap, recipientPrivkey: key)
    }

    private func rememberWrap(_ id: String) -> Bool {
        guard seenWrapSet.insert(id).inserted else { return false }
        seenWraps.append(id)
        if seenWraps.count > 512 { seenWrapSet.remove(seenWraps.removeFirst()) }
        return true
    }

    private func mayUnwrap() -> Bool {
        let now = Date()
        unwrapTimes.removeAll { now.timeIntervalSince($0) > 60 }
        guard unwrapTimes.count < Self.unwrapsPerMinute else { return false }
        unwrapTimes.append(now)
        return true
    }

    // MARK: - Outgoing

    /// Signs the event as the account once, then wraps it for each of
    /// `wrapTo` and publishes each wrap to that person's DM relays.
    func send(_ outgoing: NIPACOutgoing) async {
        let account = self.account
        guard !account.isEmpty, NostrService.shared.activeHexPubkey == account,
              let inner = await NostrService.shared.signEventAsync(kind: outgoing.kind.rawValue,
                                                                   content: outgoing.content, tags: outgoing.tags),
              inner.pubkey == account, self.account == account else {
            #if DEBUG
            print("📞 Call \(outgoing.kind) not signed (signer refused or account changed)")
            #endif
            return
        }
        for recipient in outgoing.wrapTo {
            guard let wrap = try? CallGiftWrap.wrap(inner, to: recipient) else { continue }
            let relays = recipient == account
                ? DMService.shared.ownDMInboxRelays()
                : await DMService.shared.fetchRecipientDMRelays(recipient)
            for url in relays.prefix(Self.relayCap) {
                DMService.shared.publishAuthenticated(wrap, url: url, sender: account)
            }
        }
    }
}
