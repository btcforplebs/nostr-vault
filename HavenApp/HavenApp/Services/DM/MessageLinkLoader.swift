import Combine
import Foundation

/// Finds the posts messages link to, and never without being asked.
///
///  - Drawing a card reads what this device holds, and its own vault when that
///    runs on this device (`Reach.deviceVault`). No relay is asked.
///  - A tap asks the account's own relays.
///  - A second tap ("Look on the author's relays") asks the relays the author
///    lists (kind 10002).
///  - A relay named inside the link is never used: the sender picked it.
///  - A post its author deleted says so and is not asked for again while the app runs.
///    Nothing about a message's links is written to disk.
///
/// Answers are checked (id, signature, date) before they show.
/// Android and web twins follow the same steps.
@MainActor
final class MessageLinkLoader {
    enum State: Equatable {
        /// Not on this device: "Tap to load".
        case idle
        case loading
        /// Not on the account's relays: at least one of them looked and said so.
        case notFound
        /// Not on the author's either: at least one of those looked too.
        case notOnAuthorRelays
        case deleted
        case filled(MessageLinkPost)
    }

    /// One link's card, kept while the app runs so scrolling away and back asks nothing again.
    @MainActor
    final class Entry: ObservableObject {
        let ref: MessageLinks.Ref
        @Published fileprivate(set) var state: State = .idle
        fileprivate var askedVault = false
        fileprivate var best: MessageLinkPost?
        /// Relays that looked and don't have it (`LookupSocketPool.relayKey`).
        fileprivate var answered = Set<String>()
        fileprivate var deletions: [(by: String, at: Int64)] = []

        fileprivate init(ref: MessageLinks.Ref) { self.ref = ref }

        /// The post, once it is here.
        var post: MessageLinkPost? {
            if case .filled(let post) = state { return post }
            return nil
        }

        /// The link's own word for it until the post itself says.
        var label: String {
            if case .filled(let post) = state { return MessageLinks.label(kind: post.kind) }
            return ref.label
        }

        var author: String? {
            if case .filled(let post) = state { return post.pubkey }
            return ref.author
        }

        /// Whether "Look on the author's relays" can be offered: the link says who wrote it.
        var canAskAuthor: Bool { state == .notFound && ref.author != nil }
    }

    /// What the loader may read and whom it may ask. The app's is in
    /// MessageLinkLoader+App; tests count what is dialled.
    struct Reach {
        var account: () -> String
        var onDevice: (String) -> MessageLinkPost?
        /// The account deleted it here or on another device.
        var isDeleted: (String) -> Bool
        /// The account's vault, when its relay runs on this device; else empty.
        var deviceVault: () -> [URL]
        /// The account's vault when it runs on another machine: a relay to dial, so it waits for the tap.
        var remoteVault: () -> [URL]
        var ownRelays: () -> [URL]
        /// The author's write relays, when their list is known.
        var authorRelays: (String) -> [String]?
        /// Where relay lists are kept, asked with `ownRelays` for an unknown author's.
        var relayListIndexes: () -> [URL]
        var isValid: ([String: Any]) -> Bool
    }

    static let timeout: TimeInterval = 8
    private static let maxEntries = 500

    private let pool: LookupSocketPool
    private let reach: Reach
    private var entries: [String: Entry] = [:]
    /// Found deleted since the app opened; in memory only.
    private var deleted = Set<String>()

    init(pool: LookupSocketPool, reach: Reach) {
        self.pool = pool
        self.reach = reach
    }

    // MARK: - Drawing

    /// The card for a link, filled at once when the post is in memory. Asks nobody.
    func entry(for ref: MessageLinks.Ref) -> Entry {
        let key = reach.account() + "|" + Self.deletedID(ref)
        if let entry = entries[key] { return entry }
        if entries.count >= Self.maxEntries { entries.removeAll() }
        let entry = Entry(ref: ref)
        entries[key] = entry
        if deleted.contains(Self.deletedID(ref)) || reach.isDeleted(ref.id) {
            entry.state = .deleted
        } else if let post = reach.onDevice(ref.id) {
            entry.best = post
            entry.state = reach.isDeleted(post.id) ? .deleted : .filled(post)
        }
        return entry
    }

    /// The card came on screen: look once in the vault on this device, nowhere else.
    func drawn(_ entry: Entry) {
        guard entry.state == .idle, !entry.askedVault else { return }
        let vault = vaultMayAnswer(entry.ref) ? reach.deviceVault() : []
        guard !vault.isEmpty else { return }
        entry.askedVault = true
        ask(vault, for: entry) { _ in }
    }

    // MARK: - Tapping

    /// Asks the account's own relays; after a miss, a tap asks them again.
    /// With none to ask, or none that answered (offline), nothing was learned
    /// and the card goes back to "Tap to load".
    func load(_ entry: Entry) {
        switch entry.state {
        case .idle, .notFound, .notOnAuthorRelays: break
        case .loading, .deleted, .filled: return
        }
        entry.state = .loading
        let readsVault = vaultMayAnswer(entry.ref)
        let own = (readsVault ? reach.remoteVault() : []) + reach.ownRelays()
        ask((readsVault ? reach.deviceVault() : []) + own, for: entry) { answered in
            // The vault on this device isn't a relay that was asked.
            if entry.state == .loading { entry.state = own.contains(where: answered.contains) ? .notFound : .idle }
        }
    }

    /// The second button: the relays the author says they post to.
    func lookOnAuthorRelays(_ entry: Entry) {
        guard entry.canAskAuthor, let author = entry.ref.author else { return }
        entry.state = .loading
        let askThem: ([String]) -> Void = { [weak self] write in
            guard let self else { return }
            let own = self.reach.ownRelays().map(\.absoluteString)
            func urls(asked: [String]) -> [URL] {
                QuoteFetchRelays.relays(hints: [], authorWrite: write, asked: asked).compactMap { URL(string: $0) }
            }
            self.ask(urls(asked: own), for: entry) { _ in
                guard entry.state == .loading else { return }
                // Theirs can be among your own, asked already. With none asked
                // or none answering, the button stays.
                let looked = urls(asked: []).contains { entry.answered.contains(LookupSocketPool.relayKey($0)) }
                entry.state = looked ? .notOnAuthorRelays : .notFound
            }
        }
        if let known = reach.authorRelays(author) { askThem(known) } else { findRelays(of: author, then: askThem) }
    }

    // MARK: - Asking

    /// Whether a vault, here or on another machine, can be read for this link
    /// without reaching further: asked for someone's relay lists (10002,
    /// 10050) by kind, its engine goes and fetches them (haven-go
    /// `directoryReadAsk`). A real address is 30000-39999, so an `naddr` of
    /// any other kind is not read there.
    private func vaultMayAnswer(_ ref: MessageLinks.Ref) -> Bool {
        guard let address = QuoteReference.parseCoordinate(ref.id) else { return true }
        return (30000..<40000).contains(address.kind)
    }

    private func ask(_ urls: [URL], for entry: Entry, done: @escaping @MainActor (_ answered: Set<URL>) -> Void) {
        query(urls, filters: Self.filters(for: entry.ref), onEvent: { [weak self] in self?.take($0, for: entry) }) { answered in
            entry.answered.formUnion(answered.map(LookupSocketPool.relayKey))
            done(answered)
        }
    }

    /// `done` gets the relays that looked and finished (EOSE).
    private func query(_ urls: [URL], filters: [[String: Any]], onEvent: @escaping @MainActor ([String: Any]) -> Void,
                       done: @escaping @MainActor (_ answered: Set<URL>) -> Void) {
        var seen = Set<String>()
        let urls = urls.filter { seen.insert(LookupSocketPool.relayKey($0)).inserted }
        guard !urls.isEmpty else { return done([]) }
        var open = urls.count
        var answered = Set<URL>()
        for url in urls {
            // The pool calls back on the main queue.
            pool.query(url: url, subId: "msg-\(UUID().uuidString.prefix(8))", filters: filters, timeout: Self.timeout,
                       onMessage: { [weak self] message in
                           MainActor.assumeIsolated {
                               guard let self, let event = RelayFrame.event(message), self.reach.isValid(event) else { return }
                               onEvent(event)
                           }
                       },
                       onEnd: { outcome in
                           MainActor.assumeIsolated {
                               if outcome == .eose { answered.insert(url) }
                               open -= 1
                               if open == 0 { done(answered) }
                           }
                       })
        }
    }

    /// The post, and its author's request to delete it.
    static func filters(for ref: MessageLinks.Ref) -> [[String: Any]] {
        var post: [String: Any]
        var deletion: [String: Any] = ["kinds": [DeletedNotes.requestKind], "limit": 20]
        if let author = ref.author { deletion["authors"] = [author] }
        if let address = QuoteReference.parseCoordinate(ref.id) {
            post = ["kinds": [address.kind], "authors": [address.pubkey], "#d": [address.dTag], "limit": 1]
            deletion["#a"] = [String(ref.id.dropFirst(QuoteReference.coordinatePrefix.count))]
        } else {
            post = ["ids": [ref.id]]
            deletion["#e"] = [ref.id]
        }
        return [post, deletion]
    }

    private func take(_ event: [String: Any], for entry: Entry) {
        guard entry.state != .deleted, let post = MessageLinkPost(event: event) else { return }
        let ref = entry.ref
        if QuoteReference.event(id: post.id, kind: post.kind, pubkey: post.pubkey, tags: post.tags, matches: ref.id) {
            if let best = entry.best, best.createdAt >= post.createdAt { return }
            entry.best = post
        } else if post.kind == DeletedNotes.requestKind, Self.names(ref, in: post.tags) {
            entry.deletions.append((post.pubkey, post.createdAt))
        } else {
            return
        }
        settle(entry)
    }

    private func settle(_ entry: Entry) {
        let best = entry.best
        // Only its author can delete a post; an address is deleted up to the request's date.
        // An address holds its author. For any other post the link's author is only
        // the sender's word, so the post itself has to be found first.
        let isAddress = entry.ref.id.hasPrefix(QuoteReference.coordinatePrefix)
        let author = best?.pubkey ?? (isAddress ? entry.ref.author : nil)
        let gone = entry.deletions.contains { $0.by == author && (!isAddress || $0.at >= best?.createdAt ?? 0) }
        if gone || best.map({ reach.isDeleted($0.id) }) == true {
            entry.state = .deleted
            deleted.insert(Self.deletedID(entry.ref))
        } else if let best {
            entry.state = .filled(best)
        }
    }

    private static func names(_ ref: MessageLinks.Ref, in tags: [[String]]) -> Bool {
        let isAddress = ref.id.hasPrefix(QuoteReference.coordinatePrefix)
        let value = isAddress ? String(ref.id.dropFirst(QuoteReference.coordinatePrefix.count)) : ref.id
        return tags.contains { $0.count >= 2 && $0[0] == (isAddress ? "a" : "e") && $0[1].utf8.elementsEqual(value.utf8) }
    }

    /// The link's claimed author is part of the key: a link that names the
    /// wrong author must not mark the real post as deleted.
    private static func deletedID(_ ref: MessageLinks.Ref) -> String { ref.id + "|" + (ref.author ?? "") }

    private func findRelays(of author: String, then use: @escaping ([String]) -> Void) {
        var newest: MessageLinkPost?
        query(reach.ownRelays() + reach.relayListIndexes(),
              filters: [["kinds": [10002], "authors": [author], "limit": 1]],
              onEvent: { event in
                  guard let list = MessageLinkPost(event: event), list.kind == 10002, list.pubkey == author,
                        list.createdAt > newest?.createdAt ?? -1 else { return }
                  newest = list
              },
              done: { _ in
                  use((newest?.tags ?? []).filter { $0.count >= 2 && $0[0] == "r" && ($0.count < 3 || $0[2] != "read") }.map { $0[1] })
              })
    }
}
