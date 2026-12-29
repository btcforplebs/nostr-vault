import Foundation
import Combine

/// The account's own custom emoji, read from Nostr: the newest kind 10030
/// (NIP-51), its single `emoji` tags, and the 30030 sets its `a` tags add.
/// Cached on disk so the picker has them at once; refreshed at launch and
/// whenever the picker opens. Adding or removing a set (the Vault's Emoji
/// page) is `EmojiVaultStore.setListed`. Android: `service/EmojiListRepository.kt`.
@MainActor
final class EmojiListService: ObservableObject {
    static let shared = EmojiListService()

    @Published private(set) var library = EmojiLibrary()
    /// The signed 30030 behind each set in `library`, by address, from the
    /// last refresh (not cached): the Emoji page resends and keeps these.
    private(set) var setEvents: [String: NostrEvent] = [:]
    /// The 10030 the library was read from, for the Emoji page's edits.
    private(set) var listEvent: NostrEvent?
    /// The account whose 10030 read a relay has answered this run (found or
    /// not): until then "not in your list" can't be told (Your old sets waits).
    @Published private(set) var answeredFor = ""
    /// The list is being asked for right now.
    @Published private(set) var isReading = false

    /// Set by `FeedActions.make`, the one place every screen's actions come from.
    weak var nostrService: NostrService?

    private var refreshing: Task<Void, Never>?
    /// Bumped per read; only the newest read's answer is kept.
    private var generation = 0
    /// The account the running and last read are for: a switch starts it
    /// over, so the account left's read neither blocks nor ages the new
    /// one's (V-A7).
    private var slot = AccountReadSlot()
    /// How old the library may get before `refresh()` asks again. Every
    /// screen's `FeedActions.make` calls it, and a SwiftUI view re-creates
    /// its actions on each redraw, so at once a minute an idle app opened
    /// ten relay sockets a minute for this alone (sweep 2026-11-01). The
    /// picker opening asks with `pickerMaxAge`.
    static let refreshEvery: TimeInterval = 30 * 60
    static let pickerMaxAge: TimeInterval = 60
    /// Sets read per refresh (the Emoji page lists them all; was 20 for the
    /// picker alone). Fetched together, `setsPerRequest` to a REQ.
    static let maxSets = 100
    private static let setsPerRequest = 50

    private var cacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("emoji_library.json")
    }

    init() {
        if let url = cacheURL, let data = try? Data(contentsOf: url),
           let cached = try? JSONDecoder().decode(EmojiLibrary.self, from: data) {
            library = cached
        }
    }

    /// Asks the relays again when the library is older than `maxAge`. Shows
    /// nothing of another account's.
    func refresh(maxAge: TimeInterval = refreshEvery, force: Bool = false) {
        // Saved copies draw first everywhere an emoji shows.
        EmojiVaultStore.shared.useActiveAccount()
        // The Emoji page can open before any screen has made its actions.
        let nostrService = self.nostrService ?? NostrService.shared
        let owner = nostrService.activeHexPubkey
        guard !owner.isEmpty else { return }
        if !library.owner.isEmpty, library.owner != owner {
            library = EmojiLibrary(owner: owner)
            setEvents = [:]
            listEvent = nil
        }
        if slot.arrive(owner) {
            refreshing?.cancel()
            refreshing = nil
        }
        guard slot.isDue(reuseFor: maxAge, force: force) else { return }
        slot.start()
        isReading = true
        generation &+= 1
        let ticket = generation
        // Public relays at most once a day (PublicListAsk); after this
        // device changed the list (`refreshNow`), every time.
        let askPublic = maxAge == 0 || PublicListAsk.isDue("emojiList", account: owner)
        refreshing = Task { [weak self] in
            let (answered, loaded) = await Self.load(owner: owner, nostrService: nostrService, askPublic: askPublic)
            guard let self, self.generation == ticket else { return }
            self.refreshing = nil
            self.isReading = false
            guard self.slot.finish(for: owner), nostrService.activeHexPubkey == owner else { return }
            if answered { self.answeredFor = owner }
            guard let loaded else { return }
            // A set whose relay didn't answer keeps what it had.
            let shown = self.library.owner == owner ? self.library.sets : []
            let library = EmojiLibrary(owner: owner, single: loaded.single, sets: EmojiListParse.sets(
                addresses: loaded.addresses, found: loaded.sets, shown: shown))
            self.setEvents = loaded.events.merging(
                self.setEvents.filter { loaded.addresses.contains($0.key) }) { new, _ in new }
            self.listEvent = loaded.list
            self.library = library
            if let url = self.cacheURL, let data = try? JSONEncoder().encode(library) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Refresh now, whatever the library's age (after an add or remove): a
    /// read already under way is dropped, since it may predate the change.
    func refreshNow() {
        refreshing?.cancel()
        refreshing = nil
        refresh(maxAge: 0, force: true)
    }

    private struct Loaded {
        let single: [CustomEmoji]
        /// Every set the list names, in its order.
        let addresses: [String]
        /// The ones a relay answered with.
        let sets: [String: EmojiLibrary.EmojiSet]
        let list: NostrEvent
        let events: [String: NostrEvent]
    }

    private static func load(owner: String, nostrService: NostrService,
                             askPublic: Bool) async -> (answered: Bool, loaded: Loaded?) {
        let ask = Array(Set(ConfigService.shared.config.readRelays + (askPublic ? MuteListStore.extraRelays : [])))
        let lookup = await nostrService.lookupNewestReplaceable(kind: 10030, for: owner, alsoAsk: ask)
        if askPublic {
            PublicListAsk.noteAnswered("emojiList", account: owner, answeredBy: lookup.answeredBy,
                                       publicRelays: MuteListStore.extraRelays)
        }
        guard let list = lookup.event else { return (!lookup.answeredBy.isEmpty, nil) }
        let parsed = EmojiListParse.list(list.tags)
        let addresses = Array(parsed.setAddresses.prefix(maxSets))
        let events = await fetchSets(addresses, ask: ask, nostrService: nostrService)
        let sets = Dictionary(uniqueKeysWithValues: events.map { address, event in
            (address, EmojiListParse.set(address: address, tags: event.tags))
        })
        return (true, Loaded(single: parsed.single, addresses: addresses, sets: sets, list: list, events: events))
    }

    /// The newest signed 30030 for each address, asked of the account's
    /// write and read relays plus `ask` and each author's outbox, `setsPerRequest` to a REQ.
    static func fetchSets(_ addresses: [String], ask: [String], nostrService: NostrService) async -> [String: NostrEvent] {
        let refs = addresses.compactMap { a in EmojiListParse.setRef(a).map { (a, $0) } }
        var out: [String: NostrEvent] = [:]
        for start in stride(from: 0, to: refs.count, by: setsPerRequest) {
            let chunk = Array(refs[start..<min(start + setsPerRequest, refs.count)])
            let authors = Array(Set(chunk.map(\.1.pubkey)))
            // The account's own write relays too: its own sets live there.
            var relays = ConfigService.shared.config.writeRelays
            for extra in ConfigService.shared.config.readRelays + ask + authors.flatMap({ nostrService.outboxRelays[$0] ?? [] }) where !relays.contains(extra) {
                relays.append(extra)
            }
            let filter: [String: Any] = ["kinds": [30030], "authors": authors, "#d": Array(Set(chunk.map(\.1.d)))]
            let found = await nostrService.fetchEvents(filter: filter, from: relays)
            for (address, ref) in chunk {
                let mine = found.filter { $0.kind == 30030 && $0.pubkey == ref.pubkey && Self.dTag($0.tags) == ref.d }
                if let newest = mine.max(by: { $0.created_at != $1.created_at ? $0.created_at < $1.created_at : $0.id > $1.id }) {
                    out[address] = newest
                }
            }
        }
        return out
    }

    private static func dTag(_ tags: [[String]]) -> String {
        tags.first { $0.count >= 2 && $0[0] == "d" }?[1] ?? ""
    }
}
