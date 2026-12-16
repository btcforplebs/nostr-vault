import Foundation

/// Pure parsing for a live stream's chat (NIP-53 kind 1311) and the zap
/// receipts (NIP-57 kind 9735) that are addressed to the same stream.
///
/// Kept free of SwiftUI and Combine so `MediaLogicTests` can compile it: the
/// awkward parts here — a zap receipt is signed by the *provider*, not the
/// person who paid, and half of them omit the amount tag — are exactly the
/// parts worth testing without a running app.

/// One row in the chat column.
struct LiveChatMessage: Identifiable, Equatable {
    enum Payload: Equatable {
        case chat
        /// Amount in sats. Zero means the receipt carried no amount we could read.
        case zap(sats: Int)
    }

    let id: String
    /// The person to attribute the row to. For a zap that is the payer taken
    /// from the embedded request, never the receipt's own pubkey. Nil when a
    /// zap's request is unsigned: then nothing names who paid, and the row
    /// gets no name, profile or Mute, since a hostile stream could write any
    /// victim's key there (Tron, PR 1306).
    let authorPubkey: String?
    let createdAt: Int64
    let text: String
    let payload: Payload

    var isZap: Bool { if case .zap = payload { return true }; return false }
    var zapSats: Int? { if case .zap(let sats) = payload { return sats }; return nil }
}

enum LiveChat {
    /// The relay hint every chat message and stream zap carries. Kept because
    /// it is the address other clients look for, *not* because chat is there.
    static let streamRelay = "wss://relay.zap.stream"

    /// Where live chat actually is, measured 2026-09-07 against the 19 live
    /// playable streams on the network: zap.stream returned 0 chat events for
    /// all 19, while nos.lol returned 200 (140 chat, 60 zaps) across 4 of them,
    /// relay.damus.io 200 across 3, and relay.primal.net 200 across 2.
    /// Following the documented relay alone shows an empty room for a stream
    /// that is busy. nos.lol led that count but stopped answering
    /// (2026-10-12); relay.snort.social took its place unmeasured.
    /// damus out (bans us, Logen 2026-11-29).
    static let defaultChatRelays = [
        "wss://relay.primal.net",
        "wss://relay.snort.social"
    ]

    /// Who to ask for a stream's chat, best source first.
    ///
    /// The stream can say where its chat is (`relays` tag) and that answer
    /// beats any list of ours — but only 6 of those 19 streams published one,
    /// so it cannot be the only rung.
    static func chatRelays(streamRelays: [String], userRelays: [String], limit: Int = 5) -> [String] {
        distinctRelays(streamRelays + defaultChatRelays + userRelays + [streamRelay], limit: limit)
    }

    /// `candidates` opened as relays, each once, in order, at most `limit`.
    private static func distinctRelays(_ candidates: [String], limit: Int) -> [String] {
        var ordered: [String] = []
        var seen = Set<String>()

        for candidate in candidates {
            guard let normalized = normalizedRelay(candidate) else { continue }
            // Hosts advertise both `wss://nos.lol` and `wss://nos.lol/`; without
            // folding those together we open two sockets to the same relay and
            // print every message twice.
            let key = normalized.lowercased()
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            ordered.append(normalized)
            if ordered.count == limit { break }
        }
        return ordered
    }

    /// Where a stream's chat is read: the stream's own relays and the two
    /// fallbacks (`defaultChatRelays`), not the feed relays. Each read socket
    /// asks for the same 100-line backlog, so the feed relays only cost
    /// sockets (P9-5: a stream naming 2 relays read from 5; Android #3111).
    static func chatReadRelays(streamRelays: [String], limit: Int = 5) -> [String] {
        distinctRelays(streamRelays + defaultChatRelays, limit: limit)
    }

    /// Where a chat line goes besides the read sockets: the rest of what
    /// `chatRelays` names, so sends reach the same relays as before the read
    /// cap.
    static func chatSendOnlyRelays(streamRelays: [String], userRelays: [String], limit: Int = 5) -> [String] {
        let reads = Set(chatReadRelays(streamRelays: streamRelays, limit: limit).map { $0.lowercased() })
        return chatRelays(streamRelays: streamRelays, userRelays: userRelays, limit: limit)
            .filter { !reads.contains($0.lowercased()) }
    }

    /// A relay URL we can open, with the trailing slash folded away, or nil.
    static func normalizedRelay(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "wss" || scheme == "ws",
              url.host?.isEmpty == false
        else { return nil }
        return trimmed
    }

    /// The `a` tag every chat message and stream zap is addressed to.
    /// Built from the event's author, which is the service (not the host)
    /// when a service signs on the host's behalf.
    static func address(authorPubkey: String, identifier: String) -> String {
        "30311:\(authorPubkey):\(identifier)"
    }

    /// Who a zap for this stream should pay.
    ///
    /// NIP-53 lets the event be published by a service on the host's behalf
    /// (zap.stream does exactly this), with the real host carried as a `p` tag
    /// tagged `Host`. Paying the author in that case pays the service.
    static func hostPubkey(authorPubkey: String, tags: [[String]]) -> String {
        let host = tags.first { tag in
            tag.count >= 4 && tag[0] == "p" && tag[3].lowercased() == "host" && !tag[1].isEmpty
        }
        return host?[1] ?? authorPubkey
    }

    /// Whether a stream belongs in a Following feed.
    ///
    /// A service such as shosho.live publishes every stream under its own key,
    /// with the streamer only in the `Host` p tag, so checking the author alone
    /// never matches anyone the owner follows. Other p tags (guests, speakers)
    /// do not count: a followed guest does not make the stream theirs.
    static func isFollowed(authorPubkey: String, tags: [[String]], follows: Set<String>) -> Bool {
        follows.contains(authorPubkey) || follows.contains(hostPubkey(authorPubkey: authorPubkey, tags: tags))
    }

    /// NIP-53: a `live` event not updated for an hour may be treated as ended.
    /// Running streams are republished every few minutes (viewer counts), so
    /// an older one is a stream whose host quit without saying so — measured
    /// 2026-09-26, every such tile's URL was a 404.
    static let staleAfterSeconds: Int64 = 60 * 60

    /// Whether a stream's announcement still means it is on air at `now`.
    static func isOnAir(status: String?, createdAt: Int64, ends: Int64?, now: Int64) -> Bool {
        if let status, status != "live" { return false }
        if let ends, ends <= now { return false }
        // No subtraction on the relay's value: `now - createdAt` overflowed
        // for a created_at near Int64.min and crashed every Live open.
        guard createdAt <= now + 600 else { return false }   // FeedEventTime.futureSlack (not in every target)
        return createdAt >= now - staleAfterSeconds
    }

    /// Only an HLS playlist is a live stream the player can open. `streaming`
    /// also carries web pages (a youtube.com/live link, 2026-09-26), which
    /// AVPlayer takes and then shows nothing.
    static func isPlayableStreamURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return false }
        return url.path.lowercased().hasSuffix(".m3u8")
    }

    /// The first `streaming` tag the player can open. zap.stream publishes two
    /// — HLS and a `moq://` one — and nothing fixes their order, so taking the
    /// first tag would drop a playable stream whenever `moq://` comes first.
    static func playableStreamURL(tags: [[String]]) -> URL? {
        for tag in tags where tag.count >= 2 && tag[0] == "streaming" {
            let raw = tag[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: raw), isPlayableStreamURL(url) { return url }
        }
        return nil
    }

    /// Pictures for a stream's tile, best first: `thumb`, a frame of the
    /// broadcast itself (zap.stream and its forks, refreshed every
    /// republish), then `image`, the host's cover art. Measured 2026-10-04:
    /// 3 of 9 live streams carried `thumb`, and every one also had an `image`.
    static func previewImageURLs(tags: [[String]]) -> [URL] {
        var urls: [URL] = []
        for name in ["thumb", "image"] {
            guard let raw = tags.first(where: { $0.count >= 2 && $0[0] == name })?[1]
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  !urls.contains(url) else { continue }
            urls.append(url)
        }
        return urls
    }

    /// Builds a row from a relay event, or nil if it is not one we render.
    ///
    /// The event's own signature must already be checked. `verifyRequest` is
    /// `NostrEventVerifier.isValid(json:)` in the app; it checks the zap
    /// request embedded in a receipt, which nothing else signs.
    /// `streamAddress` is the stream the chat is for: a zap names its payer
    /// only if their signed request was made for it.
    static func message(id: String, pubkey: String, kind: Int, createdAt: Int64,
                        content: String, tags: [[String]], streamAddress: String? = nil,
                        verifyRequest: (String) -> Bool = { _ in false }) -> LiveChatMessage? {
        guard !id.isEmpty else { return nil }

        if kind == 1311 {
            let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return LiveChatMessage(id: id, authorPubkey: pubkey, createdAt: createdAt,
                                   text: text, payload: .chat)
        }

        guard kind == 9735 else { return nil }

        let request = zapRequest(from: tags)
        // The receipt is signed by the LNURL provider, so the payer can only
        // come from the embedded request, and only when that request carries
        // the payer's own signature. The receipt's `P` tag and the request's
        // unsigned pubkey are whatever the receipt's signer wrote. The
        // request must also name this stream: every request is public, so
        // a real one from another note could be wrapped in a fresh receipt
        // (Tron, PR 1306).
        let description = tags.first { $0.count >= 2 && $0[0] == "description" }?[1]
        let payer = request.flatMap { request -> String? in
            guard let streamAddress,
                  request.tags.contains(where: { $0.count >= 2 && $0[0] == "a" && $0[1] == streamAddress }),
                  description.map(verifyRequest) == true else { return nil }
            return request.pubkey
        }
        let sats = zapAmountSats(receiptTags: tags, requestTags: request?.tags ?? [])
        let comment = (request?.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return LiveChatMessage(id: id, authorPubkey: payer, createdAt: createdAt,
                               text: comment, payload: .zap(sats: sats))
    }

    /// Amount in sats, read from the request's `amount` tag, then the receipt's
    /// own, then the invoice itself. zap.stream receipts routinely carry only
    /// the bolt11, so without the last rung most stream zaps render as "0".
    static func zapAmountSats(receiptTags: [[String]], requestTags: [[String]]) -> Int {
        func msats(_ tags: [[String]]) -> Int? {
            guard let raw = tags.first(where: { $0.count >= 2 && $0[0] == "amount" })?[1],
                  let value = Int(raw), value > 0 else { return nil }
            return value
        }
        if let msat = msats(requestTags) ?? msats(receiptTags) { return msat / 1000 }
        if let bolt11 = receiptTags.first(where: { $0.count >= 2 && $0[0] == "bolt11" })?[1] {
            return satsFromBolt11(bolt11) ?? 0
        }
        return 0
    }

    /// Amount in sats from a receipt alone, reading its embedded request.
    static func zapAmountSats(receiptTags: [[String]]) -> Int {
        zapAmountSats(receiptTags: receiptTags, requestTags: zapRequest(from: receiptTags)?.tags ?? [])
    }

    /// Sats from a BOLT-11 invoice, or nil when it states none.
    ///
    /// The reading lives in ``Bolt11`` because the wallet needs the same
    /// answer before you pay an invoice, and two copies of this would drift.
    static func satsFromBolt11(_ invoice: String) -> Int? { Bolt11.sats(invoice) }

    // MARK: - Private

    struct ZapRequest {
        let pubkey: String
        let content: String
        let tags: [[String]]
    }

    /// The zap request lives as JSON inside the receipt's `description` tag.
    static func zapRequest(from receiptTags: [[String]]) -> ZapRequest? {
        guard let description = receiptTags.first(where: { $0.count >= 2 && $0[0] == "description" })?[1],
              !description.isEmpty else { return nil }

        func parse(_ text: String) -> [String: Any]? {
            guard let data = text.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }

        // Some providers copy the request through a channel that leaves raw
        // control characters in the string, which JSONSerialization rejects.
        let json = parse(description) ?? parse(String(description.unicodeScalars.filter {
            $0.value >= 0x20 || $0 == "\n" || $0 == "\t"
        }))

        guard let json,
              let pubkey = json["pubkey"] as? String, !pubkey.isEmpty else { return nil }
        return ZapRequest(pubkey: pubkey,
                          content: json["content"] as? String ?? "",
                          tags: json["tags"] as? [[String]] ?? [])
    }
}

// MARK: - The Live feed's Global side

extension LiveChat {
    /// Who the Live feed's Global side lets in.
    enum GlobalGate: Equatable {
        /// The shield is set to Everyone.
        case everyone
        /// The Web of Trust. Empty while the graph is still being built, and
        /// then nobody passes: an account that has a graph coming must not
        /// flash unfiltered first.
        case trusted(Set<String>)
        /// The graph is built and names nobody: the account follows no one
        /// yet. Fails open, like the topic feed, minus adult streams, so a new
        /// account has somewhere to find people.
        case newAccount
    }

    static func globalGate(trust: Set<String>?, hasNoWebOfTrustYet: Bool) -> GlobalGate {
        guard let trust else { return .everyone }
        return trust.isEmpty && hasNoWebOfTrustYet ? .newAccount : .trusted(trust)
    }

    /// A stream marked adult by its tags (NIP-36 content warning, a NIP-32
    /// content-warning label, #nsfw and the like) or by its title or summary
    /// (🔞, "NSFW"). The title matters: of the 5 streams live on the default
    /// relays on 2026-10-12, the adult one carried no tag at all, only a 🔞.
    static func isAdultStream(tags: [[String]]) -> Bool {
        if TopicFeedFilter.isAdult(tags) { return true }
        if tags.contains(where: { $0.count >= 2 && $0[0] == "L" && $0[1].lowercased() == "content-warning" }) {
            return true
        }
        let text = tags.filter { $0.count >= 2 && ($0[0] == "title" || $0[0] == "summary") }
            .map { $0[1].lowercased() }
            .joined(separator: " ")
        if text.contains("🔞") { return true }
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return words.contains { TopicFeedFilter.adultHashtags.contains($0) }
    }

    /// What an empty Live grid says.
    struct EmptyLiveText: Equatable {
        enum Action: Equatable { case showGlobal, tryAgain }
        let title: String
        let message: String
        let action: Action
        let noConnection: Bool
    }

    /// `gate` is nil on the Following side. Nothing here blames Nostr: an
    /// empty grid says who was asked about, so it reads as "nobody in that
    /// group is streaming", not as a broken feed.
    static func emptyLiveText(followSetIsEmpty: Bool, loadFailed: Bool, gate: GlobalGate?) -> EmptyLiveText {
        if followSetIsEmpty {
            return EmptyLiveText(title: "Nobody you follow is live",
                                 message: "You don't follow anyone yet. Global shows everyone who is streaming.",
                                 action: .showGlobal, noConnection: false)
        }
        if loadFailed {
            return EmptyLiveText(title: "Could not reach any relay",
                                 message: "Live streams come from other people's relays, so this one needs a connection.",
                                 action: .tryAgain, noConnection: true)
        }
        switch gate {
        case nil:
            return EmptyLiveText(title: "Nobody you follow is live",
                                 message: "Switch to Global to see who else is streaming.",
                                 action: .showGlobal, noConnection: false)
        case .trusted(let trust) where trust.isEmpty:
            return EmptyLiveText(title: "Building your web of trust",
                                 message: "Streams from people in your network show here once it's ready.",
                                 action: .tryAgain, noConnection: false)
        case .trusted:
            return EmptyLiveText(title: "Nobody in your network is live",
                                 message: "Nobody in your web of trust is streaming right now.",
                                 action: .tryAgain, noConnection: false)
        case .everyone, .newAccount:
            return EmptyLiveText(title: "Nothing live right now",
                                 message: "Nobody is streaming right now. Check back later.",
                                 action: .tryAgain, noConnection: false)
        }
    }
}
