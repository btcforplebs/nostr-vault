import Foundation

/// A note that says "I boosted this episode / track". Podcasting 2.0 apps
/// (OnlyBoosts, Boost Me Bitch, Fountain, MSP 2.0 …) all write the same
/// NIP-73 tags and each its own text, so the tags decide
/// (`RESEARCH/PC20_ONLYBOOSTS_BOOSTMEBITCH.md` §3, ChadFarrow/PC20-Nostr
/// `pc20-boost-notes.md`):
///
/// ```
/// ["i","podcast:guid:<show>", <hint>]       the show, first
/// ["i","podcast:item:guid:<item>", <hint>]  the boosted item, right after
///                                           (Fountain writes it right before)
/// ["t","boostagram"] / ["amount", msat] / ["q", <9735>] / nostr:nevent1…
/// ```
///
/// Older OnlyBoosts notes without tags still count by their text:
///
/// ```
/// ⚡Just boosted 121 sats 📱 via OnlyBoosts Radio
/// 🎙️ Sense Of Awe • Sense Of Awe
/// 🎵 Sense Of Awe - Haleen
/// https://onlyboosts.social/episode/ec63b782-…
/// ```
///
/// The note row shows a Play row for it (`BoostPlayCard`).
struct BoostNote: Hashable, Sendable {
    /// The show's feed GUID: the note's first `podcast:guid` tag.
    var showGUID: String?
    /// The boosted episode / track: the `podcast:item:guid` paired with
    /// the first show.
    var itemGUID: String?
    /// The web page the note links for the episode: its `r` tag, else an
    /// `i` tag's hint, else the last link in the text. Nil is fine when the
    /// note has a show GUID: the show is then looked up by GUID.
    var pageURL: URL?
    /// The 🎵 line ("Sense Of Awe - Haleen"), else nil.
    var trackLine: String?
    /// The 🎙 line ("Show • Episode"), else nil.
    var showLine: String?
    /// What the "<who> boosted N sats to <what>" sentence names, minus its
    /// "from …" / "via …" tail (Boost Me Bitch, MSP 2.0), else nil.
    var sentenceTarget: String?

    /// What the Play row names: the 🎵 line, else the 🎙 line's episode,
    /// else the sentence's target.
    var label: String? { trackLine ?? episodeTitle ?? sentenceTarget ?? showLine }

    /// The episode title in the 🎙 line, after its " • ".
    var episodeTitle: String? {
        guard let showLine, let r = showLine.range(of: " • ") else { return nil }
        let t = showLine[r.upperBound...].trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    /// The show title in the 🎙 line, before its " • ".
    var showTitle: String? {
        guard let showLine else { return nil }
        let head = showLine.components(separatedBy: " • ").first?.trimmingCharacters(in: .whitespaces)
        return head?.isEmpty == false ? head : nil
    }

    /// Whether the note names only a show (an album, say): Play then
    /// starts its first item.
    var showOnly: Bool { itemGUID == nil && trackLine == nil && showLine == nil && showGUID != nil }

    /// A boost note, or nil. With a `podcast:guid` / `podcast:item:guid`
    /// tag, a note counts when it also shows payment (OnlyBoosts'
    /// `classify.py` rule): a `t` boost / boostagram / value4value, an
    /// `amount`, a quoted receipt (`q`, `nostr:nevent1…`), or "boosted" /
    /// "sats" in the text. Without one, the old OnlyBoosts text: "boosted"
    /// beside a 🎙/🎵 line, and a page to find it from.
    init?(tags: [[String]], content: String) {
        var ids: [(id: PodcastID, hint: String?)] = []
        var rTag: String?
        var paid = false
        for tag in tags where tag.count >= 2 {
            switch tag[0] {
            case "t" where Self.boostTopics.contains(tag[1].lowercased()):
                paid = true
            case "amount" where (Int64(tag[1]) ?? 0) > 0:
                paid = true
            case "q" where !tag[1].isEmpty:
                paid = true
            case "r" where rTag == nil:
                rTag = tag[1]
            case "i":
                guard let id = PodcastID(value: tag[1]) else { continue }
                if case .publisher = id { continue }
                let hint = tag.count >= 3 && !tag[2].isEmpty ? tag[2] : nil
                ids.append((id, hint))
            default:
                continue
            }
        }
        let (show, item) = Self.boosted(ids)

        var trackLine: String?
        var showLine: String?
        var sentence: String?
        var lastLink: String?
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if trackLine == nil, let rest = Self.after("🎵", in: line) { trackLine = rest }
            if showLine == nil, let rest = Self.after("🎙", in: line) { showLine = rest }
            if sentence == nil { sentence = Self.sentenceTarget(in: line) }
            if line.hasPrefix("https://"), !line.contains(" "), !Self.isImage(line) { lastLink = line }
        }
        let lower = content.lowercased()
        let saysBoost = lower.contains("boosted")
        if !paid {
            paid = saysBoost || lower.contains("nostr:nevent1") || lower.contains("nostr:note1")
                || lower.range(of: "\\b[0-9][0-9,]* ?sats?\\b", options: .regularExpression) != nil
        }
        let hints = [item?.hint, show?.hint].compactMap { $0 }
        let page = ([rTag] + hints + [lastLink]).compactMap { $0 }.compactMap(Self.httpsURL).first

        if show != nil || item != nil {
            guard paid else { return nil }
            // Something to find the show by.
            guard show != nil || page != nil else { return nil }
        } else {
            // No tags: the old OnlyBoosts text.
            guard saysBoost, trackLine != nil || showLine != nil, page != nil else { return nil }
        }
        self.showGUID = show?.guid
        self.itemGUID = item?.guid
        self.pageURL = page
        self.trackLine = trackLine
        self.showLine = showLine
        self.sentenceTarget = sentence
    }

    /// `init` for a note row, skipping the work for the many notes that
    /// can't be boosts: no podcast `i` tag and no "boosted".
    static func find(tags: [[String]], content: String) -> BoostNote? {
        let tagged = tags.contains { $0.count >= 2 && $0[0] == "i" && $0[1].hasPrefix("podcast:") }
        guard tagged || content.range(of: "boosted", options: .caseInsensitive) != nil else { return nil }
        return BoostNote(tags: tags, content: content)
    }

    /// `t` values that mark a boost.
    static let boostTopics: Set<String> = ["boost", "boostagram", "value4value"]

    /// The boosted show and item from the note's `i` tags, in order: the
    /// first show, and the item right after it (the spec's order) or right
    /// before it (Fountain's). Later pairs (the song a split paid, the
    /// playlist it was heard on) are left out. A note with items and no
    /// show keeps its first item.
    static func boosted(_ ids: [(id: PodcastID, hint: String?)])
        -> (show: (guid: String, hint: String?)?, item: (guid: String, hint: String?)?) {
        func item(at i: Int) -> (guid: String, hint: String?)? {
            guard ids.indices.contains(i), case .episode(let g) = ids[i].id else { return nil }
            return (g, ids[i].hint)
        }
        guard let first = ids.firstIndex(where: { if case .show = $0.id { return true } else { return false } }),
              case .show(let g) = ids[first].id else {
            return (nil, item(at: 0))
        }
        return ((g, ids[first].hint), item(at: first + 1) ?? item(at: first - 1))
    }

    /// "rev.hodl boosted 121 sats to Sing For You by The Doerfels from
    /// ITDV music playlist via BoostMeBitch" → "Sing For You by The
    /// Doerfels"; "Reed boosted 100 sats → Various & Assorted" → "Various
    /// & Assorted".
    static func sentenceTarget(in line: String) -> String? {
        guard let boosted = line.range(of: " boosted ", options: .caseInsensitive) else { return nil }
        let rest = line[boosted.upperBound...]
        var target: Substring
        if let to = rest.range(of: " sats to ", options: .caseInsensitive)
            ?? rest.range(of: " sat to ", options: .caseInsensitive) {
            target = rest[to.upperBound...]
        } else if let arrow = rest.range(of: "→") {
            target = rest[arrow.upperBound...]
        } else {
            return nil
        }
        for tail in [" via ", " from "] {
            if let r = target.range(of: tail, options: [.caseInsensitive, .backwards]) {
                target = target[..<r.lowerBound]
            }
        }
        let t = target.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    /// The boost this link belongs to, when `url` is its page.
    func owns(_ url: URL) -> Bool {
        guard let pageURL else { return false }
        return Self.sameLink(url, pageURL)
    }

    /// Whether `episode` is the boosted item: by GUID when the note has
    /// one, else by the 🎵 / 🎙 title.
    func matches(_ episode: PodcastEpisode) -> Bool {
        if let itemGUID { return episode.guid == itemGUID }
        if showOnly { return false }
        let title = episode.title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return false }
        if let episodeTitle, episodeTitle.caseInsensitiveCompare(title) == .orderedSame { return true }
        if let trackLine {
            if trackLine.caseInsensitiveCompare(title) == .orderedSame { return true }
            if trackLine.lowercased().hasPrefix(title.lowercased() + " - ") { return true }
        }
        return false
    }

    /// The boosted item among a show's: the matching one, or for a note
    /// that names only the show, its first.
    func item(in episodes: [PodcastEpisode]) -> PodcastEpisode? {
        showOnly ? episodes.first : episodes.first(where: matches)
    }

    /// Whether `feed` is the boosted show. With a show GUID it must be the
    /// feed's own (declared, or the UUIDv5 of its URL), so a page can't send
    /// the Play row to some other feed. Without one, any feed the page names.
    func isShow(_ feed: PodcastFeed) -> Bool {
        guard let showGUID else { return true }
        return feed.guid?.lowercased() == showGUID.lowercased()
    }

    // MARK: - Parsing helpers

    /// The rest of `line` after a leading `emoji` (and its variation
    /// selector), trimmed; nil when the line doesn't start with it.
    static func after(_ emoji: String, in line: String) -> String? {
        // By scalar: "🎙️" (with U+FE0F) is one Character that "🎙" is
        // not a prefix of.
        let mark = Array(emoji.unicodeScalars)
        var rest = Substring(line).unicodeScalars[...]
        guard rest.starts(with: mark) else { return nil }
        rest = rest.dropFirst(mark.count)
        while let first = rest.first,
              first.properties.isVariationSelector || CharacterSet.whitespaces.contains(first) {
            rest = rest.dropFirst()
        }
        let s = String(String.UnicodeScalarView(rest)).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    static func httpsURL(_ s: String) -> URL? {
        guard let url = URL(string: s.trimmingCharacters(in: .whitespaces)),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    static func isImage(_ s: String) -> Bool {
        let path = (URL(string: s)?.path ?? s).lowercased()
        return [".png", ".jpg", ".jpeg", ".gif", ".webp", ".avif"].contains { path.hasSuffix($0) }
    }

    /// Two links to the same page, ignoring a trailing slash and the
    /// host's case.
    static func sameLink(_ a: URL, _ b: URL) -> Bool {
        func key(_ u: URL) -> String {
            var s = (u.host?.lowercased() ?? "") + u.path
            while s.hasSuffix("/") { s.removeLast() }
            return s + "?" + (u.query ?? "")
        }
        return key(a) == key(b)
    }
}

extension PodcastFeed {
    /// Whether this feed's GUID is bound to `url`: it declares none (so its
    /// GUID is the UUIDv5 of the URL), or the one it declares is that UUIDv5.
    /// Otherwise the declared GUID is only the feed's own claim.
    func guidIsBound(toURL url: String) -> Bool {
        guard let declared = declaredGUID?.trimmingCharacters(in: .whitespaces), !declared.isEmpty else { return true }
        return declared.lowercased() == PodcastID.feedGUID(forFeedURL: url)
    }
}

// MARK: - The feed a web page names

enum BoostPageFeedLink {
    /// Bytes of the page searched for its `<link rel="alternate">`: it
    /// sits in `<head>`.
    static let maxPageBytes = 64 * 1024
    /// The most of a page read at all. The page is read to its end (see
    /// `BoostNoteResolver.feedURL`); a bigger one is dropped.
    static let maxReadBytes = 1_000_000

    /// The first RSS / Atom feed a page names with
    /// `<link rel="alternate" type="application/rss+xml" href="…">`,
    /// resolved against `page`. Only https.
    static func feedURL(inHTML html: String, page: URL) -> URL? {
        let pattern = "<link\\b[^>]*>"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        for match in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
            guard let rel = attribute("rel", in: tag)?.lowercased(),
                  rel.split(separator: " ").contains("alternate"),
                  let type = attribute("type", in: tag)?.lowercased(),
                  type.contains("rss") || type.contains("atom") || type == "application/xml",
                  let href = attribute("href", in: tag)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !href.isEmpty,
                  let url = URL(string: decodeEntities(href), relativeTo: page)?.absoluteURL,
                  url.scheme?.lowercased() == "https"
            else { continue }
            return url
        }
        return nil
    }

    /// The page's `og:image` (or `twitter:image`), https only. The page
    /// picks it, so it loads under the link-preview image rule.
    static func imageURL(inHTML html: String, page: URL) -> URL? {
        guard let re = try? NSRegularExpression(pattern: "<meta\\b[^>]*>", options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        for match in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: match.range)
            let key = (attribute("property", in: tag) ?? attribute("name", in: tag))?.lowercased()
            guard key == "og:image" || key == "twitter:image",
                  let content = attribute("content", in: tag)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let url = URL(string: decodeEntities(content), relativeTo: page)?.absoluteURL,
                  url.scheme?.lowercased() == "https" else { continue }
            return url
        }
        return nil
    }

    /// An attribute's value in one tag, quoted with " or '.
    static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "\\b\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)')"
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in [2, 3] {
            if let r = Range(m.range(at: group), in: tag) { return String(tag[r]) }
        }
        return nil
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
    }
}
