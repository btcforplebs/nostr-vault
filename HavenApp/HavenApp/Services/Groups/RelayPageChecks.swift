import Combine
import Foundation

/// Finds out what a relay runs, for its page (`GroupRelayView`), once a day
/// (`RelayPageStore`) and only when someone opens that page. Plain requests:
/// no sign-in, no cookies, no redirect followed, and never to a blocked
/// relay, this device, the local network or a `.fips` address. The rules are
/// `RelayServiceRules`.
enum RelayPageChecks {
    struct Result {
        var answer = RelayPageAnswer()
        /// Every check got some answer. Without that, it is asked again next time.
        var complete = true
    }

    // MARK: - Requests

    /// Whether the relay may be asked at all. Its name is looked up: a public
    /// name can point at a private address.
    static func allows(_ relayURL: String) async -> Bool {
        guard PublicRelayPolicy.allows(relayURL), !RelayBlocklist.isBlocked(relayURL),
              let host = URL(string: relayURL)?.host else { return false }
        return await Task.detached(priority: .userInitiated) { PrivateHostGuard.resolvesPublic(host) }.value
    }

    /// One request; at most `max` bytes of the body are read, the rest is
    /// dropped. nil when nobody answered.
    static func ask(_ url: URL, method: String = "GET", accept: String? = nil,
                    max: Int = 4096, seconds: TimeInterval = 8) async -> RelayServiceRules.Answer? {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = seconds
        config.timeoutIntervalForResource = seconds
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        guard let (bytes, response) = try? await session.bytes(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        var body = Data()
        do {
            for try await byte in bytes {
                body.append(byte)
                if body.count >= max { break }
            }
        } catch { return nil }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields { headers["\(name)".lowercased()] = "\(value)" }
        return RelayServiceRules.Answer(status: http.statusCode, headers: headers, body: body)
    }

    /// The info page (NIP-11) of the relay at `relayURL`, or why there is none.
    static func info(_ relayURL: String) async -> (info: RelayPageInfo?, answered: Bool) {
        guard let ws = URL(string: relayURL), let url = RelayInfoDocument.url(forRelay: ws),
              let answer = await ask(url, accept: "application/nostr+json", max: CappedBody.smallJSON) else { return (nil, false) }
        guard answer.status == 200 else { return (nil, true) }
        return (RelayPageInfo(document: answer.body), true)
    }

    // MARK: - Services

    static func run(_ relayURL: String, info: RelayPageInfo) async -> Result {
        var out = Result()
        async let voice = asksVoice(relayURL, info: info)
        guard info.isPyramid, let base = RelayServiceRules.httpBase(relayURL) else {
            let services = RelayServiceRules.listed(info: info, menu: [])
            out.answer.services = ordered(services + (await take(voice, &out) ? [.voice] : []))
            return out
        }
        // The front page carries the menu; it can be big (Pyramid's lists every member).
        async let front = ask(URL(string: base + "/")!, accept: "text/html", max: 2_000_000, seconds: 15)
        async let files = verdict(base + "/upload", method: "HEAD", RelayServiceRules.storesFiles)
        async let sites = verdict(base + "/nsite/caddy/ask", RelayServiceRules.answersSites)
        async let siteList = verdict(base + "/nsite/", max: 1_000_000, RelayServiceRules.listsSites)
        async let streaming = verdict(base + RelayServiceRules.nobodysStream, RelayServiceRules.streams)

        let page = await front
        if page?.status != 200 { out.complete = false }
        let menu = page.map { RelayServiceRules.menu(page: $0.text) } ?? []
        async let feeds = specialFeeds(RelayServiceRules.feedCandidates(menu: menu), relayURL: relayURL, relay: info)

        var services = RelayServiceRules.listed(info: info, menu: menu)
        if await take(voice, &out) { services.append(.voice) }
        if await take(files, &out) { services.append(.files) }
        let (asks, lists) = (await take(sites, &out), await take(siteList, &out))
        if asks, lists { services.append(.websites) }
        if await take(streaming, &out) { services.append(.streaming) }
        out.answer.services = ordered(services)
        let (found, answered) = await feeds
        out.answer.feeds = found
        if !answered { out.complete = false }
        return out
    }

    /// A check's yes or no; no answer is a no for now, and asked again.
    private static func take(_ verdict: Bool?, _ out: inout Result) -> Bool {
        if verdict == nil { out.complete = false }
        return verdict == true
    }

    private static func ordered(_ services: [RelayService]) -> [RelayService] {
        RelayService.allCases.filter(services.contains)
    }

    private static func verdict(_ address: String, method: String = "GET", max: Int = 4096,
                                _ rule: (RelayServiceRules.Answer) -> Bool) async -> Bool? {
        guard let url = URL(string: address) else { return false }
        return await ask(url, method: method, max: max).map(rule)
    }

    private static func asksVoice(_ relayURL: String, info: RelayPageInfo) async -> Bool? {
        guard info.nips.contains(29), let url = GroupVoice.probeURL(GroupRef(relayURL: relayURL, groupId: "")) else { return false }
        return await ask(url).map(RelayServiceRules.hostsVoice)
    }

    /// Whether `stream` plays right now.
    static func plays(_ stream: LiveStream) async -> Bool {
        guard let url = stream.streamingURL else { return false }
        return await ask(url).map(RelayServiceRules.plays) ?? false
    }

    // MARK: - Special feeds

    private static func specialFeeds(_ candidates: [RelayFeed], relayURL: String,
                                     relay: RelayPageInfo) async -> (feeds: [RelayFeed], answered: Bool) {
        await withTaskGroup(of: (Int, RelayFeed?, Bool).self) { group in
            for (i, feed) in candidates.enumerated() {
                group.addTask {
                    let (info, answered) = await info(relayURL + feed.path)
                    guard var found = RelayServiceRules.confirmed(feed, info: info, relay: relay) else { return (i, nil, answered) }
                    found.readers = await readers(feed.address(on: relayURL))
                    return (i, found, true)
                }
            }
            var found: [Int: RelayFeed] = [:]
            var all = true
            for await (i, feed, answered) in group {
                found[i] = feed
                if !answered { all = false }
            }
            return (found.keys.sorted().compactMap { found[$0] }, all)
        }
    }

    /// Who may read the feed at `address`: one read, without signing in.
    @MainActor
    private static func readers(_ address: String) async -> RelayFeed.Readers? {
        guard let url = URL(string: address) else { return nil }
        // No `answerRelayAuth`: a relay that wants a sign-in is told nothing.
        let client = WebSocketClient()
        client.isTemporary = true
        var watching = Set<AnyCancellable>()
        let answer = await withCheckedContinuation { (done: CheckedContinuation<RelayFeed.Readers?, Never>) in
            var waiting: CheckedContinuation<RelayFeed.Readers?, Never>? = done
            let finish: @MainActor (RelayFeed.Readers?) -> Void = { waiting?.resume(returning: $0); waiting = nil }
            client.messageSubject
                .compactMap { RelayFrame.parse($0) }
                .receive(on: DispatchQueue.main)
                .sink { frame in
                    MainActor.assumeIsolated {
                        if frame.type == "EOSE" { finish(RelayServiceRules.readers(nil)) }
                        if frame.type == "CLOSED" { finish(RelayServiceRules.readers(frame.json.last as? String ?? "")) }
                    }
                }
                .store(in: &watching)
            client.$connectionState
                .receive(on: DispatchQueue.main)
                .sink { state in
                    MainActor.assumeIsolated {
                        if state == .connected { client.send(text: #"["REQ","rf",{"kinds":[1],"limit":1}]"#) }
                        if state == .error { finish(nil) }
                    }
                }
                .store(in: &watching)
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { MainActor.assumeIsolated { finish(nil) } }
            client.connect(url: url)
        }
        watching.removeAll()
        client.disconnect()
        return answer
    }
}
