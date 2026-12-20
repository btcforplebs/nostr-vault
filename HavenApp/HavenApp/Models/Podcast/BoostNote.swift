import Foundation

/// A note that says "I boosted this episode / track", as OnlyBoosts and
/// other podcast apps post them:
///
/// ```
/// ⚡Just boosted 121 sats 📱 via OnlyBoosts Radio
/// 🎙️ Sense Of Awe • Sense Of Awe
/// 🎵 Sense Of Awe - Haleen
/// https://onlyboosts.social/episode/ec63b782-…
/// ```
///
/// with NIP-73 `i` tags (`podcast:guid:…`, `podcast:item:guid:…`) when the
/// app adds them. The note row shows a Play row for it instead of only the
/// web page's card (`BoostPlayCard`).
struct BoostNote: Hashable, Sendable {
    /// The show's feed GUID, from a `podcast:guid` tag.
    var showGUID: String?
    /// The episode / track's item GUID, from a `podcast:item:guid` tag.
    var itemGUID: String?
    /// The web page the note links for the episode: its `r` tag, else an
    /// `i` tag's hint, else the last link in the text.
    var pageURL: URL?
    /// The 🎵 line ("Sense Of Awe - Haleen"), else nil.
    var trackLine: String?
    /// The 🎙 line ("Show • Episode"), else nil.
    var showLine: String?

    /// What the Play row names: the 🎵 line, else the 🎙 line's episode.
    var label: String? { trackLine ?? episodeTitle ?? showLine }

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

    /// A boost note, or nil. A note counts when it says it is a boost (a
    /// `t boost` tag, or "boosted" beside a 🎙/🎵 line) and names something
    /// to play (an item GUID, or a 🎙/🎵 line) and a page to find it from.
    init?(tags: [[String]], content: String) {
        var showGUID: String?
        var itemGUID: String?
        var hint: String?
        var rTag: String?
        var tagged = false
        for tag in tags where tag.count >= 2 {
            switch tag[0] {
            case "t" where tag[1].lowercased() == "boost" || tag[1].lowercased() == "boostagram":
                tagged = true
            case "r" where rTag == nil:
                rTag = tag[1]
            case "i":
                guard let id = PodcastID(value: tag[1]) else { continue }
                switch id {
                case .show(let g): if showGUID == nil { showGUID = g }
                case .episode(let g): if itemGUID == nil { itemGUID = g }
                case .publisher: continue
                }
                if hint == nil, tag.count >= 3, !tag[2].isEmpty { hint = tag[2] }
            default:
                continue
            }
        }
        var trackLine: String?
        var showLine: String?
        var lastLink: String?
        for raw in content.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if trackLine == nil, let rest = Self.after("🎵", in: line) { trackLine = rest }
            if showLine == nil, let rest = Self.after("🎙", in: line) { showLine = rest }
            if line.hasPrefix("https://"), !line.contains(" "), !Self.isImage(line) { lastLink = line }
        }
        let saysBoost = tagged || content.range(of: "boosted", options: .caseInsensitive) != nil
        guard saysBoost, itemGUID != nil || trackLine != nil || showLine != nil else { return nil }
        let page = [rTag, hint, lastLink].compactMap { $0 }.compactMap(Self.httpsURL).first
        guard let page else { return nil }
        self.showGUID = showGUID
        self.itemGUID = itemGUID
        self.pageURL = page
        self.trackLine = trackLine
        self.showLine = showLine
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
        let title = episode.title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return false }
        if let episodeTitle, episodeTitle.caseInsensitiveCompare(title) == .orderedSame { return true }
        if let trackLine {
            if trackLine.caseInsensitiveCompare(title) == .orderedSame { return true }
            if trackLine.lowercased().hasPrefix(title.lowercased() + " - ") { return true }
        }
        return false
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
