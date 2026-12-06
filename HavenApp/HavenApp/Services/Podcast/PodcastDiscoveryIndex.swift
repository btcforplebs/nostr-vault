import Foundation

/// Builds "shows your follows and Hop 2 talk about" from Nostr events alone
/// (B5, design §6 + §11; Logen 2026-11-25: Nostr only, no directory, no
/// fountain.fm page reads; 2026-12-01: follows plus Hop 2).
///
/// Events go in raw; every person is judged by the one WoT gate when the
/// result is built, so a web change re-sorts without a refetch:
/// - `.inside` (you, follows, vouched hop 2) counts as `.web`;
/// - `.loose` (one hop past your web) counts as `.circle`, and circle-only
///   rows are rationed with `WebGate.capLoose`;
/// - `.outside` and `.blocked` count for nothing.
///
/// Sources, in the design's order: kind 10054 `url` items (RSS) and `p` items
/// (NIP-F4 shows); NIP-F4 10154 + 54 and podstr 30054 (audio on Nostr);
/// `r` tags and links that look like RSS; Fountain-style kind 1 notes with
/// NIP-73 `i` tags, minus boost bots (`PodcastSpamFilter`).
struct PodcastDiscoveryIndex {
    /// Replaceable lists, newest per author.
    private var favorites: [String: PodcastDiscoveryEvent] = [:]
    private var showMeta: [String: PodcastDiscoveryEvent] = [:]
    /// podstr episodes, newest per author + `d`.
    private var podstr: [String: PodcastDiscoveryEvent] = [:]
    /// Notes by id; NIP-F4 episodes newest per author + item guid
    /// (an edit is a new 54 with the same guid), else by id.
    private var others: [String: PodcastDiscoveryEvent] = [:]
    /// Hosts' own 10064/10164 lists, which back a 10154 `p` host claim.
    private var claims = PodcastHostClaims()

    /// Fountain-style notes kept after the spam filter, for the boosts row.
    var boostNotes: [PodcastDiscoveryEvent] {
        others.values.filter { $0.kind == PodcastDiscoveryKind.note }
    }

    var eventCount: Int { favorites.count + showMeta.count + podstr.count + others.count }

    /// Every host a show's 10154 names, so the caller can fetch their
    /// 10064/10164 lists.
    var namedHosts: [String] {
        Array(Set(showMeta.values.flatMap { Self.hosts($0) }))
    }

    mutating func ingest(_ events: [PodcastDiscoveryEvent]) {
        for e in events { ingest(e) }
    }

    mutating func ingest(_ e: PodcastDiscoveryEvent) {
        let author = e.pubkey.lowercased()
        switch e.kind {
        case PodcastDiscoveryKind.favorites: keepNewest(&favorites, key: author, e)
        case PodcastDiscoveryKind.nativeShow: keepNewest(&showMeta, key: author, e)
        case PodcastDiscoveryKind.podstrEpisode:
            guard e.firstTag("audio") != nil else { return }
            keepNewest(&podstr, key: author + ":" + (e.value("d") ?? ""), e)
        case PodcastDiscoveryKind.nativeEpisode:
            guard e.firstTag("audio") != nil else { return }
            if let guid = Self.itemGUID(e) {
                keepNewest(&others, key: "54:" + author + ":" + guid, e)
            } else {
                others[e.id] = e
            }
        case let k where PodcastDiscoveryKind.authoredPodcasts.contains(k):
            claims.ingest(e)
        case PodcastDiscoveryKind.note:
            guard !PodcastSpamFilter.isSpam(e) else { return }
            others[e.id] = e
        default: return
        }
    }

    private func keepNewest(_ map: inout [String: PodcastDiscoveryEvent], key: String, _ e: PodcastDiscoveryEvent) {
        if let old = map[key], old.createdAt > e.createdAt || (old.createdAt == e.createdAt && old.id <= e.id) { return }
        map[key] = e
    }

    // MARK: - Result

    func result(in web: WebGate.Web) -> PodcastDiscoveryResult {
        var memo: [String: PodcastDiscoveryRing?] = [:]
        func ring(_ e: PodcastDiscoveryEvent) -> PodcastDiscoveryRing? {
            let subject = WebGate.Subject.note(id: e.id, author: e.pubkey, content: e.content, tags: e.tags)
            return Self.ring(WebGate.judge(subject, in: web, reach: .webAndLoose))
        }
        func ring(person: String) -> PodcastDiscoveryRing? {
            let key = person.lowercased()
            if let hit = memo[key] { return hit }
            let r = Self.ring(WebGate.judge(WebGate.Subject(signer: key), in: web, reach: .webAndLoose))
            memo[key] = r
            return r
        }
        func blocked(_ person: String) -> Bool {
            WebGate.isBlocked(WebGate.Subject(signer: person.lowercased()), in: web)
        }

        var feeds: [String: DiscoveredPodcastFeed] = [:]
        var shows: [String: DiscoveredNostrShow] = [:]
        var mentions: [String: PodcastMention] = [:]

        func addFeed(_ url: String, _ source: DiscoveredPodcastFeed.Source, by e: PodcastDiscoveryEvent, _ r: PodcastDiscoveryRing) {
            var f = feeds[url] ?? DiscoveredPodcastFeed(url: url)
            f.sources.insert(source)
            f.people.add(e.pubkey, ring: r, at: e.createdAt)
            feeds[url] = f
        }

        // 10054: RSS urls and NIP-F4 shows people chose.
        for e in favorites.values {
            guard let r = ring(e) else { continue }
            for tag in e.tags where tag.count >= 2 {
                switch tag[0] {
                case "url":
                    if let u = PodcastFeedLink.feedURL(tag[1]) ?? Self.httpURL(tag[1]) { addFeed(u, .favorites, by: e, r) }
                case "p":
                    let show = tag[1].lowercased()
                    guard Self.isHexKey(show), !blocked(show) else { continue }
                    var s = shows[show] ?? DiscoveredNostrShow(pubkey: show)
                    s.people.add(e.pubkey, ring: r, at: e.createdAt)
                    shows[show] = s
                default: break
                }
            }
        }

        // NIP-F4 episodes (signed by the show) and podstr episodes (signed
        // by the podcaster): a row when the signer passes the gate or someone
        // who does listed the show.
        for e in Array(others.values) + Array(podstr.values) where e.kind != PodcastDiscoveryKind.note {
            let author = e.pubkey.lowercased()
            guard !blocked(author), let ep = Self.episode(e) else { continue }
            let r = ring(e)
            let hostRing = verifiedHosts(showMeta[author], show: author).compactMap { ring(person: $0) }.max()
            guard r != nil || hostRing != nil || shows[author] != nil else { continue }
            var s = shows[author] ?? DiscoveredNostrShow(pubkey: author)
            if let best = [r, hostRing].compactMap({ $0 }).max() { s.people.add(author, ring: best, at: e.createdAt) }
            s.episodes.append(ep)
            shows[author] = s
            for u in PodcastFeedLink.feedURLs(in: e) { if let r { addFeed(u, .link, by: e, r) } }
        }

        // NIP-F4 show metadata, for shows already in, or whose key or a host
        // passes the gate.
        for (author, e) in showMeta where !blocked(author) {
            let (hosts, claimed) = claims.split(hosts: Self.hosts(e), show: author)
            let best = ([ring(e)] + hosts.map { ring(person: $0) }).compactMap { $0 }.max()
            guard shows[author] != nil || best != nil else { continue }
            var s = shows[author] ?? DiscoveredNostrShow(pubkey: author)
            s.title = e.value("title") ?? e.value("name")
            s.summary = e.value("description") ?? (e.content.isEmpty ? nil : e.content)
            s.imageURL = e.value("image")
            s.website = e.value("website")
            s.hosts = hosts
            s.claimedHosts = claimed
            if let best { s.people.add(author, ring: best, at: e.createdAt) }
            shows[author] = s
        }

        // Fountain-style notes: NIP-73 mentions and RSS links.
        for e in others.values where e.kind == PodcastDiscoveryKind.note {
            guard let r = ring(e) else { continue }
            let ids = PodcastID.all(inTags: e.tags)
            // A note with a made-up GUID is bot output as a whole.
            guard !ids.contains(where: { PodcastSpamFilter.isFakeGUID($0.id.guid) }) else { continue }
            for u in PodcastFeedLink.feedURLs(in: e) { addFeed(u, .link, by: e, r) }
            let showID = ids.first { if case .show = $0.id { return true }; return false }
            let episodes = ids.filter { if case .episode = $0.id { return true }; return false }
            let named = episodes.isEmpty ? (showID.map { [$0] } ?? []) : episodes
            for (id, hint) in named {
                var m = mentions[id.value] ?? PodcastMention(podcastID: id)
                if id != showID?.id, m.showID == nil { m.showID = showID?.id }
                if m.hint == nil { m.hint = hint }
                m.people.add(e.pubkey, ring: r, at: e.createdAt)
                if !m.noteIds.contains(e.id) { m.noteIds.append(e.id) }
                mentions[id.value] = m
            }
        }

        for (k, s) in shows {
            var s = s
            s.episodes.sort { $0.published > $1.published }
            shows[k] = s
        }
        return PodcastDiscoveryResult(
            feeds: Self.ranked(Array(feeds.values), people: \.people),
            shows: Self.ranked(Array(shows.values).filter { !$0.episodes.isEmpty || $0.people.count > 0 }, people: \.people),
            mentions: Self.ranked(Array(mentions.values), people: \.people))
    }

    // MARK: - Helpers

    /// Hosts a show names that also list the show themselves (F4: a 10154
    /// `p` host "must be checked against" the host's 10064/10164).
    private func verifiedHosts(_ meta: PodcastDiscoveryEvent?, show: String) -> [String] {
        claims.split(hosts: Self.hosts(meta), show: show).verified
    }

    /// An episode's NIP-73 item guid, the key that survives an edit.
    static func itemGUID(_ e: PodcastDiscoveryEvent) -> String? {
        for (id, _) in PodcastID.all(inTags: e.tags) { if case .episode(let g) = id, !g.isEmpty { return g } }
        return nil
    }

    static func ring(_ v: WebGate.Verdict) -> PodcastDiscoveryRing? {
        switch v {
        case .inside: return .web
        case .loose: return .circle
        case .outside, .blocked: return nil
        }
    }

    /// Web rows first, then more people, then newest; circle-only rows
    /// rationed as hop 3 is everywhere else (`WebGate.capLoose`).
    static func ranked<T>(_ rows: [T], people: KeyPath<T, PodcastDiscoveryPeople>) -> [T] {
        let sorted = rows.sorted {
            let a = $0[keyPath: people], b = $1[keyPath: people]
            if a.ring != b.ring { return a.ring > b.ring }
            if a.count != b.count { return a.count > b.count }
            return a.latest > b.latest
        }
        return WebGate.capLoose(sorted,
                                verdict: { $0[keyPath: people].ring == .web ? .inside : .loose },
                                author: { $0[keyPath: people].pubkeys.first ?? "" },
                                isReply: { _ in false })
    }

    static func episode(_ e: PodcastDiscoveryEvent) -> NostrPodcastEpisode? {
        guard let audio = e.firstTag("audio"), let url = httpURL(audio[1]) else { return nil }
        let published = e.value("published_at").flatMap { Int64($0) }
            ?? e.value("pubdate").flatMap { PodcastFeedParser.date($0) }.map { Int64($0.timeIntervalSince1970) }
            ?? e.createdAt
        return NostrPodcastEpisode(
            eventId: e.id, kind: e.kind, pubkey: e.pubkey.lowercased(),
            title: e.value("title") ?? "",
            summary: e.value("description") ?? (e.content.isEmpty ? nil : e.content),
            audioURL: url,
            mimeType: audio.count > 2 && !audio[2].isEmpty ? audio[2] : nil,
            byteSize: audio.count > 3 ? Int64(audio[3]) : nil,
            duration: e.value("duration").flatMap { PodcastFeedParser.seconds($0) },
            published: published,
            imageURL: e.value("image"),
            podcastIDs: PodcastID.all(inTags: e.tags).map(\.id),
            dTag: e.kind == PodcastDiscoveryKind.podstrEpisode ? e.value("d") : nil)
    }

    static func hosts(_ meta: PodcastDiscoveryEvent?) -> [String] {
        guard let meta else { return [] }
        return meta.tags.compactMap { t in
            guard t.count >= 2, t[0] == "p", isHexKey(t[1].lowercased()) else { return nil }
            return t[1].lowercased()
        }
    }

    static func httpURL(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(),
              scheme == "https" || scheme == "http", u.host?.isEmpty == false else { return nil }
        return t
    }

    static func isHexKey(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
    }
}
