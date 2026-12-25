import Foundation
import Combine

/// Chat for one live stream (NIP-53 kind 1311), with the stream's zap receipts
/// (kind 9735) mixed into the same column — which is how every other live
/// client shows them, and the only reason a zap is worth sending in public.
///
/// One instance per open player, not a singleton: the subscription is scoped to
/// a single stream address and must die with the sheet.
@MainActor
final class LiveChatService: ObservableObject {
    @Published private(set) var messages: [LiveChatMessage] = []
    @Published private(set) var isSending = false
    /// The stream's emoji reactions (plan §5b), each once it passed the accept
    /// rules, and your own as you send it. The player floats them; nothing is kept.
    let reactions = PassthroughSubject<ReactionBurst.Reaction, Never>()

    /// The newest 300. A busy stream will outrun any list we keep, and the
    /// interesting end is the bottom.
    private static let maxMessages = 300

    private var clients: [WebSocketClient] = []
    private var cancellables = Set<AnyCancellable>()
    private var collected: [String: LiveChatMessage] = [:]
    private var address: String?
    /// Muted from this chat while it was open.
    private var hidden = Set<String>()
    /// Signatures are checked here, not on main: a busy stream answers with
    /// a hundred events from each of five relays.
    private static let verifyQueue = DispatchQueue(label: "com.haven.live-chat-verify", qos: .userInitiated)
    /// Relay rows are shown in batches, at most one every `publishDelay`.
    /// Opening a chat brings up to a hundred old rows from each relay, one at
    /// a time; publishing each one moved the list a hundred times.
    private var pendingPublish: DispatchWorkItem?
    private static let publishDelay: TimeInterval = 0.15

    deinit {
        clients.forEach { $0.disconnect() }
    }

    func connect(to stream: LiveStream) {
        guard address != stream.address else { return }
        disconnect()
        address = stream.address
        collected.removeAll()
        messages = []
        openSockets(for: stream, reactionsSince: Int64(Date().timeIntervalSince1970) - ReactionWire.streamSlack)
    }

    /// The stream whose sockets `pauseInBackground` closed.
    private var pausedStream: LiveStream?

    /// The app went to the background: the sockets close and the rows stay.
    /// Nobody can see the chat, and each relay's traffic woke the radio
    /// (perf review #5: 6-10 sockets open with the screen locked).
    func pauseInBackground(_ stream: LiveStream) {
        guard address == stream.address, !clients.isEmpty else { return }
        pausedStream = stream
        closeSockets()
    }

    /// Back in front: the same stream's chat picks up from its newest row
    /// (a minute's overlap; rows already shown are skipped by id).
    func resumeInForeground() {
        guard let stream = pausedStream, address == stream.address else { return }
        pausedStream = nil
        openSockets(for: stream, reactionsSince: Int64(Date().timeIntervalSince1970))
    }

    /// `reactionsSince`: a minute back on open; from now on a resume, since
    /// old reactions never float.
    private func openSockets(for stream: LiveStream, reactionsSince: Int64) {
        let relayURLs = Self.relayURLs(for: stream)
        guard !relayURLs.isEmpty else { return }

        let subId = "livechat-\(UUID().uuidString.prefix(8))"
        // Reactions ride the same sockets on a REQ of their own (plan §5b).
        let reactionSubId = "livereact-\(UUID().uuidString.prefix(8))"
        let me = ConfigService.shared.activeAccountHexPubkey
        // The one gate (`WebGate.chatRow`): chat from outside your web stays
        // out; the host, the stream's publisher and you always show. A zap
        // from outside keeps its amount, not its words.
        let gate = FeedService.shared.feedGate
        let always: Set<String> = [stream.hostPubkey, stream.authorPubkey, ConfigService.shared.activeAccountHexPubkey]

        for url in relayURLs {
            let client = WebSocketClient()
            client.isTemporary = true
            // NIP-42 on your own relays: a refused REQ is signed for and sent again.
            client.answerRelayAuth()
            clients.append(client)

            // Rows are parsed and verified on `verifyQueue`, then land on the
            // main actor before they touch `collected`, which is what keeps
            // five simultaneous answers from racing on one dictionary.
            let address = stream.address
            client.messageSubject
                .receive(on: Self.verifyQueue)
                .compactMap { Self.verifiedRow(message: $0, address: address) }
                .receive(on: DispatchQueue.main)
                .sink { [weak self] row in
                    self?.handle(row: row, address: address, gate: gate, always: always)
                }
                .store(in: &cancellables)

            let blocked = gate.blocked
            client.messageSubject
                .receive(on: Self.verifyQueue)
                .compactMap { LiveReactionFeed.row(message: $0, address: address, me: me, blocked: blocked,
                                                   now: Int64(Date().timeIntervalSince1970)) }
                .receive(on: DispatchQueue.main)
                .sink { [weak self] r in
                    guard let self, self.address == address, !self.hidden.contains(r.from) else { return }
                    self.reactions.send(r)
                }
                .store(in: &cancellables)

            // A dropped line is dialled again, and picks up from the newest row.
            var opened = false
            client.keepOpen(url, wanted: { [weak self, weak client] in
                self?.clients.contains { $0 === client } ?? false
            }, ask: { [weak self] client in
                guard let self, self.address == address else { return }
                if let text = self.chatRequest(subId: subId, address: address) { client.send(text: text) }
                let since = opened ? Int64(Date().timeIntervalSince1970) : reactionsSince
                if let text = LiveReactionFeed.request(subId: reactionSubId, address: address, since: since) {
                    client.send(text: text)
                }
                opened = true
            }).store(in: &cancellables)
        }
    }

    /// The chat REQ: everything recent, or from a minute before the newest
    /// row already here (rows are skipped by id).
    private func chatRequest(subId: String, address: String) -> String? {
        var filter: [String: Any] = ["kinds": [1311, 9735], "#a": [address], "limit": 100]
        if let newest = collected.values.map(\.createdAt).max() { filter["since"] = newest - 60 }
        guard let data = try? JSONSerialization.data(withJSONObject: ["REQ", subId, filter] as [Any]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func disconnect() {
        pendingPublish?.cancel()
        pendingPublish = nil
        closeSockets()
        pausedStream = nil
        address = nil
    }

    private func closeSockets() {
        cancellables.removeAll()
        clients.forEach { $0.disconnect() }
        clients.removeAll()
    }

    /// Publishes a chat message to the stream's own relays.
    ///
    /// The vault's local relay gets a copy so the owner keeps what they said,
    /// but it cannot be the only destination: nobody else in the stream reads
    /// this device's relay, so a chat message that only goes there is a message
    /// nobody sees.
    func send(_ text: String, stream: LiveStream) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSending else { return false }
        isSending = true
        defer { isSending = false }

        let tags: [[String]] = [
            ["a", stream.address, LiveChat.streamRelay],
            ["client", "Nostr Vault"]
        ]
        guard let signed = await NostrService.shared.signEventAsync(kind: 1311, content: trimmed, tags: tags) else {
            return false
        }

        let eventDict: [String: Any] = [
            "id": signed.id,
            "pubkey": signed.pubkey,
            "created_at": signed.created_at,
            "kind": signed.kind,
            "tags": signed.tags,
            "content": signed.content,
            "sig": signed.sig
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: ["EVENT", eventDict] as [Any]),
              let payload = String(data: data, encoding: .utf8) else { return false }
        deliver(payload, stream: stream)

        // Show it immediately. The relay echo carries the same id, so the
        // dictionary collapses the two rather than double-printing.
        if let mine = LiveChat.message(id: signed.id, pubkey: signed.pubkey, kind: signed.kind,
                                       createdAt: signed.created_at, content: signed.content,
                                       tags: signed.tags) {
            collected[mine.id] = mine
            publish()
        }
        return true
    }

    /// Sends `emoji` as a kind 7 on the stream (plan §5b), the way a chat
    /// line goes: plain signed, no proof of work (a 2 s mine per tap kills a
    /// quick reaction). It shows at once; the relays' echo is the same id.
    func sendReaction(_ emoji: String, stream: LiveStream) async -> Bool {
        guard let e = ReactionBurst.oneEmoji(emoji) else { return false }
        let tags = ReactionWire.streamTags(address: stream.address, relay: LiveChat.streamRelay,
                                           host: stream.hostPubkey) + [["client", "Nostr Vault"]]
        guard let signed = await NostrService.shared.signEventAsync(kind: 7, content: e, tags: tags) // ReactionWire.streamKind
        else { return false }
        let eventDict: [String: Any] = [
            "id": signed.id, "pubkey": signed.pubkey, "created_at": signed.created_at, "kind": signed.kind,
            "tags": signed.tags, "content": signed.content, "sig": signed.sig
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: ["EVENT", eventDict] as [Any]),
              let payload = String(data: data, encoding: .utf8) else { return false }
        reactions.send(.init(id: signed.id, from: signed.pubkey, emoji: e,
                             at: Date().timeIntervalSince1970, mine: true))
        deliver(payload, stream: stream)
        return true
    }

    /// Sends an `["EVENT", …]` the way the stream's lines go: the sockets this
    /// chat already reads (the relays that carry the stream), the send-only
    /// feed relays, and a copy on the vault's own relay.
    private func deliver(_ payload: String, stream: LiveStream) {
        var reached = false
        for client in clients where client.connectionState == .connected {
            client.send(text: payload)
            reached = true
        }
        if !reached { sendOnce(payload, to: Self.relayURLs(for: stream)) }
        // The feed relays are no longer read (P9-5); the line still goes there.
        sendOnce(payload, to: Self.sendOnlyRelayURLs(for: stream))
        _ = FeedService.shared.sendToLocalRelay(payload)
    }

    /// Takes someone's rows out after they are muted from the chat, and
    /// keeps their later ones out: the block list was read once, at connect.
    func hide(authorPubkey: String) {
        hidden.insert(authorPubkey)
        collected = collected.filter { $0.value.authorPubkey != authorPubkey }
        messages.removeAll { $0.authorPubkey == authorPubkey }
    }

    // MARK: - Private

    /// Where the chat is read: the stream's own answer first, then the two
    /// relays that actually carry live chat. Reaching for the documented
    /// relay first shows an empty room. The feed relays are not read (P9-5).
    private static func relayURLs(for stream: LiveStream) -> [URL] {
        LiveChat.chatReadRelays(streamRelays: stream.chatRelays).compactMap { URL(string: $0) }
    }

    /// Where a line is sent besides the read sockets: the feed relays the
    /// chat used to read too, so sends reach the same relays as before.
    private static func sendOnlyRelayURLs(for stream: LiveStream) -> [URL] {
        LiveChat.chatSendOnlyRelays(streamRelays: stream.chatRelays,
                                    userRelays: ConfigService.shared.config.activeFeedRelays)
            .compactMap { URL(string: $0) }
    }

    /// Sends `payload` once to each of `urls` on a short-lived socket.
    private func sendOnce(_ payload: String, to urls: [URL]) {
        for url in urls {
            let client = WebSocketClient()
            client.isTemporary = true
            // NIP-42 on your own relays: a refused REQ is signed for and sent again.
            client.answerRelayAuth()
            client.$connectionState
                .receive(on: DispatchQueue.main)
                .sink { state in
                    if state == .connected {
                        client.send(text: payload)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { client.disconnect() }
                    }
                }
                .store(in: &cancellables)
            client.connect(url: url)
        }
    }

    /// Runs on `verifyQueue`. A row only exists if its event is signed by the
    /// pubkey it claims: the stream chooses the first relays this chat reads,
    /// so a hostile stream could otherwise put words, and a Mute button, under
    /// anyone's name. A zap's payer needs the embedded request's signature
    /// too, on a request made for this stream.
    nonisolated private static func verifiedRow(message: String, address: String) -> LiveChatMessage? {
        guard let data = message.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let type = json.first as? String,
              type == "EVENT", json.count >= 3,
              let event = json[2] as? [String: Any],
              let id = event["id"] as? String,
              let pubkey = event["pubkey"] as? String,
              let createdAt = event["created_at"] as? Int64,
              // A date far ahead would pin its line at the bottom for good.
              FeedEventTime.isSane(createdAt),
              let kind = event["kind"] as? Int,
              let tags = event["tags"] as? [[String]],
              let content = event["content"] as? String
        else { return nil }

        // A relay is free to answer a `#a` filter loosely; only rows tagged with
        // this exact stream belong in this chat.
        guard tags.contains(where: { $0.count >= 2 && $0[0] == "a" && $0[1] == address }),
              NostrEventVerifier.isValid(event)
        else { return nil }

        return LiveChat.message(id: id, pubkey: pubkey, kind: kind, createdAt: createdAt,
                                content: content, tags: tags, streamAddress: address,
                                verifyRequest: NostrEventVerifier.isValid(json:))
    }

    private func handle(row: LiveChatMessage, address: String, gate: WebGate.Web, always: Set<String>) {
        // A late answer from the stream that was open before.
        guard self.address == address else { return }
        // Muted from this chat's menu, for this stream only.
        if let author = row.authorPubkey, hidden.contains(author) { return }
        guard let row = WebGate.chatRow(row, in: gate, always: always) else { return }
        guard collected[row.id] == nil else { return }
        collected[row.id] = row
        schedulePublish()
    }

    /// Joins the batch that is already waiting, or starts one.
    private func schedulePublish() {
        guard pendingPublish == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingPublish = nil
            self?.publish()
        }
        pendingPublish = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.publishDelay, execute: work)
    }

    /// Whether the chat should glide to the bottom for this change. Only one
    /// new row glides; the first rows and any batch of history jump there, so
    /// opening a stream starts at the bottom instead of scrolling through.
    nonisolated static func animatesScroll(from oldCount: Int, to newCount: Int) -> Bool {
        oldCount > 0 && newCount == oldCount + 1
    }

    private func publish() {
        pendingPublish?.cancel()
        pendingPublish = nil
        var sorted = collected.values.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        }
        if sorted.count > Self.maxMessages {
            sorted.removeFirst(sorted.count - Self.maxMessages)
            collected = Dictionary(uniqueKeysWithValues: sorted.map { ($0.id, $0) })
        }
        messages = sorted
        NostrService.shared.fetchMissingProfiles(for: Array(Set(sorted.suffix(60).compactMap(\.authorPubkey))))
    }
}
