import Foundation

/// An event before it is signed: what a builder hands the signer.
struct AudioEventTemplate: Equatable, Sendable {
    var kind: Int
    var content: String
    var tags: [[String]]
}

/// Builds the NIP-F4 events a show publishes (F4 design §1b, §1d). Pure, so
/// tests check our own readers (`PodcastDiscoveryIndex`,
/// `PodcastNostrShowBuilder`) read what we write. Who signs what:
/// - the **show key** (`ShowSigner`): 10154, 54, the show's 0, 10002, 10063;
/// - the **owner**: 10064 and 10164 (both kinds until nips PR 2535 settles).
/// Android twin `data/podcast/PodcastEventBuilder.kt`.
enum PodcastEventBuilder {
    struct Show: Codable, Equatable, Sendable {
        var title: String
        var description: String = ""
        var image: String?
        var websites: [String] = []
        /// The owner, written as `p` host. Readers verify it against the
        /// owner's 10064/10164 (R0).
        var owner: String
        var cohosts: [String] = []
        /// NIP-73 `podcast:guid`, made once and kept (a UUID, lowercased).
        var guid: String
        var categories: [String] = []
        var language: String?
        /// An edit of a show already out: its own events, so the save changes
        /// only the edited fields. nil for a new show.
        var original: PodcastShowOriginal? = nil
    }

    struct Episode: Equatable, Sendable {
        var title: String
        var description: String = ""
        /// Show notes, markdown.
        var notes: String = ""
        var image: String?
        var audio: PublishedAudio
        var publishedAt: Int64
        /// NIP-73 `podcast:item:guid`. An edit keeps it (R0: newest per guid).
        var guid: String
    }

    static func newGUID() -> String { UUID().uuidString.lowercased() }

    // MARK: - Show key

    static func show(_ s: Show) -> AudioEventTemplate {
        if let original = s.original { return original.showTemplate(s) }
        var tags: [[String]] = [["title", s.title]]
        if let image = s.image, !image.isEmpty { tags.append(["image", image]) }
        if !s.description.isEmpty { tags.append(["description", s.description]) }
        for w in s.websites where !w.isEmpty { tags.append(["website", w]) }
        tags.append(["p", s.owner.lowercased(), "host"])
        for c in s.cohosts where c.lowercased() != s.owner.lowercased() { tags.append(["p", c.lowercased(), "cohost"]) }
        tags.append(["i", PodcastID.show(s.guid).value])
        tags.append(["k", PodcastID.show(s.guid).kind])
        for c in s.categories where !c.isEmpty { tags.append(["t", c.lowercased()]) }
        if let lang = s.language, !lang.isEmpty { tags.append(["language", lang]) }
        tags.append(["alt", "Podcast: \(s.title)"])
        return AudioEventTemplate(kind: PodcastDiscoveryKind.nativeShow, content: "", tags: tags)
    }

    static func episode(_ e: Episode) -> AudioEventTemplate {
        var tags: [[String]] = [["title", e.title]]
        if let image = e.image, !image.isEmpty { tags.append(["image", image]) }
        if !e.description.isEmpty { tags.append(["description", e.description]) }
        for url in e.audio.urls { tags.append(["audio", url, e.audio.mime]) }
        if !e.audio.imeta.isEmpty { tags.append(e.audio.imeta) }
        if let d = e.audio.duration { tags.append(["duration", String(d)]) }
        tags.append(["published_at", String(e.publishedAt)])
        tags.append(["i", PodcastID.episode(e.guid).value])
        tags.append(["k", PodcastID.episode(e.guid).kind])
        tags.append(["alt", "Podcast episode: \(e.title)"])
        return AudioEventTemplate(kind: PodcastDiscoveryKind.nativeEpisode, content: e.notes, tags: tags)
    }

    /// The show's kind 0, so general clients show a name. Its `lud16` is
    /// for outside clients only: our payer and RSS bridge never pay a
    /// show-signed `lud16` (Tron M1).
    static func profile(_ s: Show, lud16: String? = nil) -> AudioEventTemplate {
        if let kept = s.original?.profileTemplate(s) { return kept }
        var body: [String: String] = ["name": s.title]
        if !s.description.isEmpty { body["about"] = s.description }
        if let image = s.image, !image.isEmpty { body["picture"] = image }
        if let w = s.websites.first, !w.isEmpty { body["website"] = w }
        if let lud16, !lud16.isEmpty { body["lud16"] = lud16 }
        let data = (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data("{}".utf8)
        return AudioEventTemplate(kind: 0, content: String(data: data, encoding: .utf8) ?? "{}", tags: [])
    }

    /// The show's NIP-65 list: the owner's public write relays, so outbox
    /// readers find the show. It goes through the same filter as the
    /// account's own 10002 (wss only, no LAN, `.local` or `.ts.net` host),
    /// so a public, show-signed event never names a home Vault.
    static func relayList(writeRelays: [String]) -> AudioEventTemplate {
        let tags = HavenConfig.publicRelayListTags(ownRelays: [], read: [], write: writeRelays)
        return AudioEventTemplate(kind: 10002, content: "", tags: tags)
    }

    /// The show's BUD-03 server list, so readers can find a dead link
    /// elsewhere by hash.
    static func serverList(_ servers: [String]) -> AudioEventTemplate {
        AudioEventTemplate(kind: 10063, content: "", tags: AudioPublishPlan.publicServers(servers).map { ["server", $0] })
    }

    // MARK: - Owner

    /// The owner's authored-podcasts list under both kinds (§1d). `shows`
    /// is the full list: these are replaceable, so a missing show is a
    /// removal.
    static func ownerLists(shows: [String]) -> [AudioEventTemplate] {
        let tags = unique(shows.map { $0.lowercased() }).map { ["p", $0] }
        return PodcastDiscoveryKind.authoredPodcasts.map { AudioEventTemplate(kind: $0, content: "", tags: tags) }
    }

    /// The owner list with `show` added, keeping everything already there.
    static func adding(_ show: String, to current: [String]) -> [String] {
        unique(current.map { $0.lowercased() } + [show.lowercased()])
    }

    private static func unique(_ xs: [String]) -> [String] {
        var seen = Set<String>()
        return xs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
