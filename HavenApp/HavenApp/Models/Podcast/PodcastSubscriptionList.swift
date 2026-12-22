import Foundation

/// One show the user subscribed to: an RSS feed (`["url", <feed>]`) or a
/// NIP-F4 show by its own key (`["p", <hex>]`), as NIP-51 kind 10054 holds them.
enum PodcastSubscription: Hashable, Codable, Sendable, Identifiable {
    case feed(String)
    case show(String)

    var tag: [String] {
        switch self {
        case .feed(let url): return ["url", url]
        case .show(let pubkey): return ["p", pubkey]
        }
    }

    /// Reads a list item; nil for any other tag (kept as it was).
    init?(tag: [String]) {
        guard tag.count >= 2 else { return nil }
        switch tag[0] {
        case "url":
            guard let url = PodcastSubscription.feedURL(tag[1]) else { return nil }
            self = .feed(url)
        case "p":
            let key = tag[1].lowercased()
            guard PodcastDiscoveryIndex.isHexKey(key) else { return nil }
            self = .show(key)
        default: return nil
        }
    }

    /// Two spellings of one feed (scheme or host case, a trailing slash)
    /// are the same subscription.
    var key: String {
        switch self {
        case .feed(let url): return "url:" + Self.feedKey(url)
        case .show(let pubkey): return "p:" + pubkey.lowercased()
        }
    }

    var id: String { key }

    /// A pasted or listed link as a feed URL: http(s) with a host. `feed:`
    /// and `itpc:`/`pcast:` links (podcast-app links to a feed) become https.
    static func feedURL(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["feed://", "itpc://", "pcast://", "podcast://"] where s.lowercased().hasPrefix(prefix) {
            s = "https://" + s.dropFirst(prefix.count)
        }
        if s.lowercased().hasPrefix("feed:"), !s.lowercased().hasPrefix("feed://") {
            s = String(s.dropFirst("feed:".count))
        }
        return PodcastDiscoveryIndex.httpURL(s)
    }

    static func feedKey(_ url: String) -> String {
        let t = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var c = URLComponents(string: t) else { return t }
        c.scheme = c.scheme?.lowercased()
        c.host = c.host?.lowercased()
        var s = c.string ?? t
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}

/// The user's kind 10054 "Favorite podcasts", split the NIP-51 way: public
/// tags anyone can read, and private items NIP-44-encrypted to the user's
/// own key in `content`. Private is the default (Logen 2026-12-01, call C);
/// "Share my shows" moves every item into the public tags, and turning it
/// off moves them back. Tags this app doesn't know stay where they were.
struct PodcastSubscriptionList: Equatable, Sendable {
    static let kind = 10054

    var publicItems: [PodcastSubscription] = []
    var privateItems: [PodcastSubscription] = []
    var otherPublicTags: [[String]] = []
    var otherPrivateTags: [[String]] = []

    /// `privateTags` is the decrypted `content` already read as a tag array
    /// (`privateTags(plaintext:)`); nil when the event has no private part.
    static func read(tags: [[String]], privateTags: [[String]]?) -> PodcastSubscriptionList {
        var list = PodcastSubscriptionList()
        var seen = Set<String>()
        for tag in tags {
            if let item = PodcastSubscription(tag: tag) {
                if seen.insert(item.key).inserted { list.publicItems.append(item) }
            } else {
                list.otherPublicTags.append(tag)
            }
        }
        for tag in privateTags ?? [] {
            if let item = PodcastSubscription(tag: tag) {
                if seen.insert(item.key).inserted { list.privateItems.append(item) }
            } else {
                list.otherPrivateTags.append(tag)
            }
        }
        return list
    }

    /// NIP-51's private part: a JSON array of tags. Anything else
    /// is nil, so a write never replaces a private part it couldn't read.
    /// Blank is nil too, not "no entries" (that is "[]"): a signer can answer
    /// with nothing, and taking that for an empty list would write over every
    /// private entry.
    static func privateTags(plaintext: String) -> [[String]]? {
        let t = plaintext.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        guard let data = t.data(using: .utf8),
              let tags = try? JSONDecoder().decode([[String]].self, from: data) else { return nil }
        return tags
    }

    /// The private part of `content`: [] when there is none, nil when it can't
    /// be opened. `decrypt` takes the text and whether it is NIP-04.
    static func openPrivate(_ content: String, decrypt: (String, Bool) async throws -> String) async -> [[String]]? {
        guard !content.isEmpty else { return [] }
        guard let plain = try? await decrypt(content, content.contains("?iv=")) else { return nil }
        return privateTags(plaintext: plain)
    }

    /// Public first, then private, each once.
    var all: [PodcastSubscription] { publicItems + privateItems }
    var isEmpty: Bool { publicItems.isEmpty && privateItems.isEmpty }

    func contains(_ item: PodcastSubscription) -> Bool {
        all.contains { $0.key == item.key }
    }

    /// Whether "Share my shows" is on. Any public item means shows are
    /// visible (say a list another app made public), so the switch says so.
    /// An empty list has nothing to show; the device's last choice stands.
    func isShared(whenEmpty: Bool) -> Bool {
        if !publicItems.isEmpty { return true }
        if !privateItems.isEmpty { return false }
        return whenEmpty
    }

    mutating func add(_ item: PodcastSubscription, shared: Bool) {
        guard !contains(item) else { return }
        if shared { publicItems.append(item) } else { privateItems.append(item) }
    }

    mutating func remove(_ item: PodcastSubscription) {
        publicItems.removeAll { $0.key == item.key }
        privateItems.removeAll { $0.key == item.key }
    }

    mutating func setShared(_ on: Bool) {
        if on {
            publicItems += privateItems
            privateItems = []
        } else {
            privateItems = publicItems + privateItems
            publicItems = []
        }
    }

    var publicTags: [[String]] { otherPublicTags + publicItems.map(\.tag) }
    var privateTagList: [[String]] { otherPrivateTags + privateItems.map(\.tag) }

    /// The text to encrypt into `content`; nil when there is nothing
    /// private, so the event carries an empty `content`.
    var privatePlaintext: String? {
        let tags = privateTagList
        guard !tags.isEmpty, let data = try? JSONEncoder().encode(tags) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - One change on the newest published list

extension PodcastSubscriptionList {
    enum Change: Equatable, Sendable {
        case add(PodcastSubscription)
        case remove(PodcastSubscription)
        case share(Bool)
    }

    /// What a write publishes after `change`, built on the newest list
    /// (`tags` + its private part already read). `keepContent` is true when
    /// the private part didn't change, so the old ciphertext goes back as it
    /// was and an unchanged list isn't signed again.
    struct Edit: Equatable {
        var list: PodcastSubscriptionList
        var shared: Bool
        var keepContent: Bool
    }

    static func edit(tags: [[String]], privateTags: [[String]]?, change: Change,
                     shareWhenEmpty: Bool) -> Edit {
        var list = read(tags: tags, privateTags: privateTags)
        let before = list.privateTagList
        var shared = list.isShared(whenEmpty: shareWhenEmpty)
        switch change {
        case .add(let item): list.add(item, shared: shared)
        case .remove(let item): list.remove(item)
        case .share(let on):
            list.setShared(on)
            shared = on
        }
        return Edit(list: list, shared: shared, keepContent: list.privateTagList == before)
    }

    enum Rewrite: Equatable {
        case list(tags: [[String]], content: String)
        /// The private part couldn't be opened: nothing may be published.
        case cannotOpen
        /// The new private part couldn't be encrypted and opened again: nothing may be published.
        case cannotSeal
    }

    /// `change` made to the newest list's `tags` and encrypted `content`.
    /// `decrypt` and `encrypt` take the text and whether it is NIP-04.
    static func rewritten(tags: [[String]], content: String, change: Change, shareWhenEmpty: Bool,
                          decrypt: (String, Bool) async throws -> String,
                          encrypt: (String, Bool) async throws -> String) async -> Rewrite {
        guard let held = await openPrivate(content, decrypt: decrypt) else { return .cannotOpen }
        let edit = edit(tags: tags, privateTags: held, change: change, shareWhenEmpty: shareWhenEmpty)
        if edit.keepContent { return .list(tags: edit.list.publicTags, content: content) }
        guard let plain = edit.list.privatePlaintext else { return .list(tags: edit.list.publicTags, content: "") }
        guard let sealed = await ListMerge.sealed(plain, nip04: false, decrypt: decrypt, encrypt: encrypt)
        else { return .cannotSeal }
        return .list(tags: edit.list.publicTags, content: sealed)
    }
}
