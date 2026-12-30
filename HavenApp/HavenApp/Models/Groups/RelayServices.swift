import Foundation

/// What a group relay runs besides groups, and how each is found out
/// (PLANS/NV_GROUP_PAGES_MOCK_2026_12_26/SERVICES.md, read against Pyramid
/// v1.5.1). One rule: a service is listed only when its check says yes. An
/// error, a timeout or any other answer means no row; nothing is ever
/// called off. Pure; `RelayPageChecks` does the asking.
enum RelayService: String, Codable, CaseIterable {
    // In the order the page lists them.
    case streaming, voice, files, websites, code, search, paidPosts, linkPreviews

    /// Listed under "Behind the scenes": nobody opens it.
    var isBehindTheScenes: Bool { self == .linkPreviews }

    var title: String {
        switch self {
        case .streaming: return "Live streaming"
        case .voice: return "Voice rooms"
        case .files: return "File storage"
        case .websites: return "Websites"
        case .code: return "Code hosting"
        case .search: return "Search"
        case .paidPosts: return "Paid posts"
        case .linkPreviews: return "Link previews"
        }
    }

    var detail: String {
        switch self {
        case .streaming: return "Members broadcast video from here"
        case .voice: return "Talk out loud inside a group"
        case .files: return "Keeps photos, videos and files"
        case .websites: return "Hosts members' own websites"
        case .code: return "Keeps code projects (git)"
        case .search: return "Finds posts kept on this relay"
        case .paidPosts: return "Members can charge for a post"
        case .linkPreviews: return "Makes the little cards under links"
        }
    }

    var who: String {
        switch self {
        case .streaming: return "Anyone can watch"
        case .voice: return "Members of each group"
        case .files: return "Members upload, anyone with the link can open"
        case .websites: return "Anyone can visit"
        case .code: return "Anyone can look"
        case .search: return "Anyone"
        case .paidPosts: return "Paying readers"
        case .linkPreviews: return "Members' apps"
        }
    }

    var symbol: String {
        switch self {
        case .streaming: return "video.fill"
        case .voice: return "headphones"
        case .files: return "externaldrive.fill"
        case .websites: return "globe"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .search: return "magnifyingglass"
        case .paidPosts: return "bolt.fill"
        case .linkPreviews: return "text.below.photo"
        }
    }

    /// The page that lists what it holds, for the in-app browser.
    var browsePath: String? {
        switch self {
        case .websites: return "/nsite/"
        case .code: return "/grasp/"
        default: return nil
        }
    }
}

/// A special feed: a relay of its own at a path of this one.
struct RelayFeed: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable {
        // In the order the page lists them.
        case inbox, popular, uppermost, favorites, moderated, bookmarks, `internal`, personal
    }

    /// Who may read it, asked once without signing in. nil: it didn't say.
    enum Readers: String, Codable { case anyone, members }

    let kind: Kind
    /// `/popular`; the owner can rename it.
    let path: String
    /// The feed's own name, when the owner gave it one.
    var name: String?
    var readers: Readers?

    var id: String { path }
    var title: String { name ?? kind.title }

    /// The address its posts are read at. Bookmarks has a list per member, and everyone's at `/all`.
    func address(on relayURL: String) -> String {
        relayURL + path + (kind == .bookmarks ? "/all" : "")
    }
}

extension RelayFeed.Kind {
    var title: String {
        switch self {
        case .inbox: return "Inbox"
        case .popular: return "Popular"
        case .uppermost: return "Top posts"
        case .favorites: return "Favorites"
        case .moderated: return "Reviewed posts"
        case .bookmarks: return "Bookmarks"
        case .internal: return "Members only"
        case .personal: return "Private storage"
        }
    }

    var detail: String {
        switch self {
        case .inbox: return "Replies and mentions for members, spam filtered out"
        case .popular: return "Posts members react to most"
        case .uppermost: return "Like Popular, but harder to get into"
        case .favorites: return "Posts members picked by hand"
        case .moderated: return "Posts from outsiders that members approved"
        case .bookmarks: return "Posts members saved for later"
        case .internal: return "A private feed for members"
        case .personal: return "Each member's own private space"
        }
    }

    var symbol: String {
        switch self {
        case .inbox: return "tray.full.fill"
        case .popular: return "flame.fill"
        case .uppermost: return "crown.fill"
        case .favorites: return "star.fill"
        case .moderated: return "checkmark.seal.fill"
        case .bookmarks: return "bookmark.fill"
        case .internal: return "lock.fill"
        case .personal: return "archivebox.fill"
        }
    }
}

/// Everything the checks found, kept for a day (`RelayPageStore`).
struct RelayPageAnswer: Codable, Equatable {
    var services: [RelayService] = []
    var feeds: [RelayFeed] = []

    var count: Int { services.count + feeds.count }
}

/// How each answer is read.
enum RelayServiceRules {
    struct Answer: Equatable {
        let status: Int
        /// Lowercased names.
        var headers: [String: String] = [:]
        var body = Data()

        var text: String { String(decoding: body, as: UTF8.self) }
    }

    static func hostsVoice(_ a: Answer) -> Bool { a.status == 204 }
    static func storesFiles(_ a: Answer) -> Bool { a.status == 401 && a.headers["x-reason"]?.isEmpty == false }
    static func answersSites(_ a: Answer) -> Bool { a.status == 400 && a.text.contains("missing domain parameter") }
    static func listsSites(_ a: Answer) -> Bool { a.status == 200 && a.text.contains("sites served at") }
    static func streams(_ a: Answer) -> Bool { a.status == 403 && a.text.contains("no publisher") }
    /// The address of a stream plays now, whatever its event says.
    static func plays(_ a: Answer) -> Bool { a.status == 200 && a.text.hasPrefix("#EXTM3U") }

    /// A stream address nobody can have: a relay that streams says "no publisher".
    static let nobodysStream = "/stream/live/" + String(repeating: "0", count: 64) + ".m3u8"

    /// What the info page and the front page's menu say by themselves.
    static func listed(info: RelayPageInfo, menu: [MenuLink]) -> [RelayService] {
        var out: [RelayService] = []
        if info.hostsCode { out.append(.code) }
        if info.nips.contains(50) { out.append(.search) }
        if info.nips.contains(63), menu.contains(where: { $0.path == "/paywall" }) { out.append(.paidPosts) }
        if menu.contains(where: { $0.path == "/linkpreview" }) { out.append(.linkPreviews) }
        return out
    }

    // MARK: - The menu

    /// A link of the front page's menu: `/popular` and its words.
    struct MenuLink: Equatable {
        let path: String
        let text: String
    }

    /// The links to this relay's own pages in the page's `<nav>`. Only a
    /// plain one-part path counts: it is asked for next.
    static func menu(page: String) -> [MenuLink] {
        guard let start = page.range(of: "<nav", options: .caseInsensitive),
              let end = page.range(of: "</nav>", options: .caseInsensitive, range: start.upperBound..<page.endIndex)
        else { return [] }
        let nav = String(page[start.lowerBound..<end.lowerBound])
        guard let link = try? NSRegularExpression(
            pattern: #"<a\s[^>]*?href=["']?(/[A-Za-z0-9_-]+)/?["'\s>](.*?)</a>"#,
            options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        return link.matches(in: nav, range: NSRange(nav.startIndex..., in: nav)).compactMap { match in
            guard let path = Range(match.range(at: 1), in: nav), let rest = Range(match.range(at: 2), in: nav) else { return nil }
            // What is left of the opening tag (nothing when the match ended on its `>`).
            var words = String(nav[rest])
            if nav[nav.index(before: rest.lowerBound)] != ">", let close = words.firstIndex(of: ">") {
                words = String(words[words.index(after: close)...])
            }
            words = words.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&nbsp;", with: " ")
            return MenuLink(path: String(nav[path]), text: words.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        }
    }

    /// The special feeds worth asking for. A renamed one reads "lux
    /// (popular)"; without brackets the path is the kind. Internal and
    /// personal are usually left out of the menu, so their usual paths are tried.
    static func feedCandidates(menu: [MenuLink]) -> [RelayFeed] {
        var found: [RelayFeed.Kind: String] = [:]
        for link in menu {
            var name = String(link.path.dropFirst())
            if link.text.hasSuffix(")"), let open = link.text.lastIndex(of: "(") {
                name = String(link.text[link.text.index(after: open)...].dropLast())
            }
            guard let kind = RelayFeed.Kind(rawValue: name.lowercased()), found[kind] == nil else { continue }
            found[kind] = link.path
        }
        for kind in [RelayFeed.Kind.internal, .personal] where found[kind] == nil { found[kind] = "/" + kind.rawValue }
        return RelayFeed.Kind.allCases.compactMap { kind in found[kind].map { RelayFeed(kind: kind, path: $0) } }
    }

    /// `feed` once its own info page proved it is on: a feed that is off can
    /// still answer 200, but only a real one has the relay's `self`.
    static func confirmed(_ feed: RelayFeed, info: RelayPageInfo?, relay: RelayPageInfo) -> RelayFeed? {
        guard let info, let key = relay.selfKey, info.selfKey == key else { return nil }
        var out = feed
        let plain = [feed.kind.rawValue, String(feed.path.dropFirst()).lowercased(), ""]
        if !plain.contains(info.name.lowercased()) { out.name = info.name }
        return out
    }

    /// The relay's answer to one unsigned read of a feed.
    static func readers(_ closed: String?) -> RelayFeed.Readers? {
        guard let closed else { return .anyone }
        let why = closed.lowercased()
        return AuthRequired.asks(closed) || why.hasPrefix("restricted") ? .members : nil
    }

    // MARK: - Live

    /// The live events the relay has, newest first.
    static let liveFilters: [[String: Any]] = [["kinds": [LiveAnnouncement.kind], "limit": 100]]

    /// Streams that say they are live from this relay: the address is
    /// exactly this host's, and the key in it is the event's own author, so
    /// nobody can put another person on air. Still to be checked: `plays`.
    static func liveCandidates(_ streams: [LiveStream], relayURL: String, blocked: Set<String>) -> [LiveStream] {
        guard let base = httpBase(relayURL) else { return [] }
        var newest: [String: LiveStream] = [:]
        for s in streams where s.createdAt > newest[s.address]?.createdAt ?? .min { newest[s.address] = s }
        return newest.values
            .filter {
                $0.status?.lowercased() == "live" && !$0.isBlocked(blocked)
                    && $0.streamingURL?.absoluteString.lowercased() == "\(base)/stream/live/\($0.authorPubkey.lowercased()).m3u8"
            }
            .sorted { ($0.createdAt, $0.address) > ($1.createdAt, $1.address) }
            .map { var stream = $0; stream.groupRelay = relayURL; return stream }
    }

    /// `wss://host[:port]` as https, nil for a relay that isn't at its host's root.
    static func httpBase(_ relayURL: String) -> String? {
        guard relayURL.hasPrefix("wss://"), !GroupRef(relayURL: relayURL, groupId: "").hasPath else { return nil }
        return "https://" + relayURL.dropFirst("wss://".count)
    }
}
