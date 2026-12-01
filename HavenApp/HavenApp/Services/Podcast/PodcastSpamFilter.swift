import Foundation

/// Drops the boost-bot and junk notes that make up most podcast talk on
/// relays (design §6: in the newest 500 kind 1 notes on relay.fountain.fm,
/// BoostMeBitch, BoostMeBuddy and Boostr_Bot wrote 185; among Logen's
/// follows BoostMeBuddy, bullishBoosts, onlyboosts, BoostMeBitch and
/// localbitcoiners led). The WoT gate removes most of them; this catches the
/// ones a follow runs.
enum PodcastSpamFilter {
    /// `client` tag names (lowercased, letters and digits only) treated as
    /// bots. Edit this list to add or forgive a client.
    static let botClients: Set<String> = [
        "boostmebitch", "boostmebuddy", "boostrbot", "bullishboosts", "onlyboosts",
        "localbitcoiners",
    ]

    /// Any client whose name says "boost" is a boost relay, not a person
    /// talking (`Boostr_Bot`, `bullishBoosts` and new ones alike).
    static func isBotClient(_ client: String) -> Bool {
        let key = String(client.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains))
        return botClients.contains(key) || key.contains("boost")
    }

    /// A GUID made of one repeated character (`ffff…`, `gggg…`) is a fake.
    static func isFakeGUID(_ guid: String) -> Bool {
        let body = guid.lowercased().filter { $0 != "-" }
        return body.count >= 8 && Set(body).count <= 1
    }

    /// Hosts that only ever appear in junk `r` tags.
    static let junkHosts: Set<String> = ["example.com", "www.example.com", "localhost"]

    /// Whether a kind 1 note is bot output rather than a person's words.
    static func isSpam(_ event: PodcastDiscoveryEvent) -> Bool {
        if let client = event.value("client"), isBotClient(client) { return true }
        let rs = event.tags.filter { $0.count >= 2 && $0[0] == "r" }.map { $0[1] }
        if !rs.isEmpty, rs.allSatisfy({ isJunkURL($0) }) { return true }
        return false
    }

    static func isJunkURL(_ s: String) -> Bool {
        guard let host = URL(string: s)?.host?.lowercased() else { return true }
        return junkHosts.contains(host)
    }
}

/// Picks out the links that look like a podcast's RSS feed. Only a hint:
/// B6 fetches the URL and keeps it only if `PodcastFeedParser` reads a
/// channel from it.
enum PodcastFeedLink {
    private static let linkPattern = try! NSRegularExpression(
        pattern: #"https?://[^\s<>"'\)\]]+"#, options: [.caseInsensitive])

    /// Path names a feed usually ends in.
    private static let feedNames: Set<String> = ["rss", "feed", "rss.xml", "feed.xml", "podcast.xml", "podcast", "itunes.xml"]

    /// Normalised (https kept as written, fragment dropped) when `s` looks
    /// like a feed, else nil.
    static func feedURL(_ s: String) -> String? {
        var raw = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = raw.last, ".,;:!?".contains(last) { raw.removeLast() }
        guard var comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = comps.host?.lowercased(), !host.isEmpty,
              !PodcastSpamFilter.junkHosts.contains(host)
        else { return nil }
        let path = comps.path.lowercased()
        let last = path.split(separator: "/").last.map(String.init) ?? ""
        let looksLikeFeed = host.hasPrefix("feed.") || host.hasPrefix("feeds.") || host.hasPrefix("rss.")
            || feedNames.contains(last) || last.hasSuffix(".rss") || last.hasSuffix(".xml")
            || path.contains("/rss/") || path.contains("/feed/")
        guard looksLikeFeed else { return nil }
        // An episode file on a feed host is not the feed.
        if [".mp3", ".m4a", ".mp4", ".ogg", ".opus", ".wav", ".aac"].contains(where: last.hasSuffix) { return nil }
        comps.fragment = nil
        return comps.string
    }

    /// Feed-looking URLs in an event: its `r` tags, then links in its text.
    static func feedURLs(in event: PodcastDiscoveryEvent) -> [String] {
        var out: [String] = []
        for tag in event.tags where tag.count >= 2 && tag[0] == "r" {
            if let u = feedURL(tag[1]), !out.contains(u) { out.append(u) }
        }
        let text = event.content
        for m in linkPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text), let u = feedURL(String(text[r])) else { continue }
            if !out.contains(u) { out.append(u) }
        }
        return out
    }
}
