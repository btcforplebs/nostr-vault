import Foundation

/// Reads one show's RSS feed into a `PodcastFeed`, on the device, with
/// Foundation's `XMLParser` (no network, no third-party code). Namespaces
/// are matched by URI, so a feed that binds iTunes to an odd prefix still
/// reads. External entities are never resolved.
enum PodcastFeedParser {
    /// Feeds bigger than this are refused rather than parsed. The largest
    /// feed sampled for the design (1,925 episodes) was well under it.
    static let maxFeedBytes = 32 << 20

    /// Nil when the data is too big, not XML, or has no `<channel>`.
    static func parse(_ data: Data, feedURL: String? = nil) -> PodcastFeed? {
        guard data.count <= maxFeedBytes else { return nil }
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        let ok = parser.parse()
        // A feed cut off near the end still has its channel and most items;
        // keep what was read as long as the channel itself was.
        guard delegate.sawChannel, ok || !delegate.feed.title.isEmpty else { return nil }
        var feed = delegate.feed
        feed.feedURL = feedURL
        feed.linkedNpub = PodcastNostrLink.npub(
            socialInteract: delegate.socialNostr,
            personHrefs: delegate.personHrefs,
            ownerText: delegate.ownerText,
            description: feed.summary
        )
        return feed
    }

    // MARK: - Namespaces

    private static let namespaces: [String: String] = [
        "http://www.itunes.com/dtds/podcast-1.0.dtd": "itunes",
        "https://podcastindex.org/namespace/1.0": "podcast",
        "http://podcastindex.org/namespace/1.0": "podcast",
        "https://github.com/Podcastindex-org/podcast-namespace/blob/main/docs/1.0.md": "podcast",
        "http://purl.org/rss/1.0/modules/content/": "content",
        "http://www.w3.org/2005/Atom": "atom",
        "http://search.yahoo.com/mrss/": "media",
    ]

    /// "itunes:image", "podcast:guid", or a bare RSS name like "title".
    static func key(local: String, uri: String?, qName: String?) -> String {
        if let uri, !uri.isEmpty {
            if let p = namespaces[uri] { return "\(p):\(local)" }
            return "?:\(local)"
        }
        // Undeclared prefix: trust what the feed wrote.
        if let q = qName, q.contains(":") { return q.lowercased().hasPrefix("itunes:") ? "itunes:" + local : q }
        return local
    }

    // MARK: - Values

    /// `<itunes:duration>`: "3600", "3600.5", "62:03" or "1:02:03".
    static func seconds(_ s: String) -> Int? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 3 else { return nil }
        var total = 0.0
        for p in parts {
            guard let v = Double(p), v >= 0 else { return nil }
            total = total * 60 + v
        }
        return Int(total)
    }

    private static let dateFormats = [
        "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz",
        "EEE, d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss zzz",
        "dd MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "dd MMM yyyy HH:mm:ss zzz",
        "EEE, dd MMM yyyy HH:mm Z", "EEE, dd MMM yyyy HH:mm zzz",
        "yyyy-MM-dd'T'HH:mm:ssZZZZZ",
    ]

    private static let formatters: [DateFormatter] = dateFormats.map { f in
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = f
        return df
    }

    /// RFC 822 `<pubDate>`, the common sloppy variants, and ISO 8601.
    static func date(_ s: String) -> Date? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        for f in formatters { if let d = f.date(from: t) { return d } }
        return nil
    }

    static func yes(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t == "yes" || t == "true"
    }

    // MARK: - Delegate

    private final class Delegate: NSObject, XMLParserDelegate {
        var feed = PodcastFeed(title: "")
        var sawChannel = false
        var socialNostr: [String] = []
        var personHrefs: [String] = []
        var ownerText = ""

        private var stack: [String] = []
        private var text = ""
        private var item: PodcastEpisode?
        private var blockID: String?
        private var feedSummaryFallback: String?
        private var itemSummaryFallback: String?

        private var inItem: Bool { item != nil }
        private var inChannelValue: Bool { !inItem && stack.contains("podcast:value") }
        private var inOwner: Bool { stack.contains("itunes:owner") }

        func parser(_ parser: XMLParser, didStartElement local: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes a: [String: String] = [:]) {
            let k = PodcastFeedParser.key(local: local, uri: namespaceURI, qName: qName)
            stack.append(k)
            text = ""
            switch k {
            case "channel": sawChannel = true
            case "item": item = PodcastEpisode(title: "")
            case "enclosure" where inItem:
                if var ep = item, ep.enclosureURL == nil {
                    ep.enclosureURL = clean(a["url"])
                    ep.enclosureType = clean(a["type"])
                    ep.enclosureLength = a["length"].flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0 > 0 ? $0 : nil }
                    item = ep
                }
            case "itunes:image":
                if var ep = item { ep.imageURL = ep.imageURL ?? clean(a["href"]); item = ep }
                else { feed.imageURL = clean(a["href"]) ?? feed.imageURL }
            case "podcast:chapters" where inItem:
                if var ep = item { ep.chaptersURL = ep.chaptersURL ?? clean(a["url"]); item = ep }
            case "podcast:transcript" where inItem:
                if var ep = item { ep.transcriptURL = ep.transcriptURL ?? clean(a["url"]); item = ep }
            case "podcast:block": blockID = clean(a["id"])
            case "podcast:valueRecipient" where inChannelValue:
                if let type = clean(a["type"]), let address = clean(a["address"]) {
                    feed.valueRecipients.append(PodcastValueRecipient(
                        name: clean(a["name"]), type: type, address: address,
                        split: Int(a["split"] ?? "") ?? 0,
                        isFee: PodcastFeedParser.yes(a["fee"] ?? "")))
                }
            case "podcast:socialInteract" where !inItem:
                if a["protocol"]?.lowercased() == "nostr" {
                    socialNostr += [a["accountId"], a["uri"]].compactMap { clean($0) }
                }
            case "podcast:person" where !inItem:
                if let h = clean(a["href"]) { personHrefs.append(h) }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, foundCDATA data: Data) {
            text += String(decoding: data, as: UTF8.self)
        }

        func parser(_ parser: XMLParser, didEndElement local: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            let k = stack.popLast() ?? local
            let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { text = "" }
            if inOwner, k != "itunes:owner", !v.isEmpty { ownerText += " " + v }
            if var ep = item {
                switch k {
                case "item":
                    if ep.summary == nil { ep.summary = itemSummaryFallback }
                    itemSummaryFallback = nil
                    if !ep.title.isEmpty || ep.enclosureURL != nil { feed.episodes.append(ep) }
                    item = nil
                    return
                case "title": if ep.title.isEmpty { ep.title = v }
                case "guid": ep.guid = v.isEmpty ? nil : v
                case "link": ep.link = clean(v)
                case "description": ep.summary = clean(v) ?? ep.summary
                case "itunes:summary", "content:encoded":
                    itemSummaryFallback = itemSummaryFallback ?? clean(v)
                case "pubDate": ep.published = PodcastFeedParser.date(v)
                case "itunes:duration": ep.duration = PodcastFeedParser.seconds(v)
                case "itunes:season", "podcast:season": ep.season = ep.season ?? Int(v)
                case "itunes:episode", "podcast:episode": ep.episodeNumber = ep.episodeNumber ?? Int(v)
                case "itunes:block": ep.isBlocked = PodcastFeedParser.yes(v)
                default: break
                }
                item = ep
                return
            }
            switch k {
            case "channel":
                if feed.summary == nil { feed.summary = feedSummaryFallback }
            case "title" where stack.last == "channel": feed.title = v
            case "link" where stack.last == "channel": feed.link = clean(v)
            case "url" where stack.last == "image": feed.imageURL = feed.imageURL ?? clean(v)
            case "description" where stack.last == "channel": feed.summary = clean(v)
            case "itunes:summary" where stack.last == "channel": feedSummaryFallback = clean(v)
            case "itunes:author" where stack.last == "channel": feed.author = clean(v)
            case "language" where stack.last == "channel": feed.language = clean(v)
            case "podcast:guid": feed.declaredGUID = clean(v)
            case "podcast:medium": feed.medium = clean(v)?.lowercased()
            case "podcast:license": feed.license = clean(v)
            case "itunes:block" where stack.last == "channel":
                if PodcastFeedParser.yes(v) { feed.isBlocked = true }
            case "podcast:block":
                // Only an unbounded block names us; a slugged one names
                // another service (we have no slug in the list).
                if blockID == nil, PodcastFeedParser.yes(v) { feed.isBlocked = true }
                blockID = nil
            default: break
            }
        }

        private func clean(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
    }
}
