import Combine
import Foundation

/// Reads the notes behind your accounts' reposts, likes and bookmarks
/// (`VaultOwnStuff`) so the Vault's search can match them beside what they
/// wrote. All of it comes from this device; what the device no longer holds
/// is fetched from relays afterwards (`older`), never waited for. A read is
/// kept a minute, so typing does not repeat it per word.
@MainActor
final class VaultOwnStuffLoader: ObservableObject {
    static let shared = VaultOwnStuffLoader()

    struct Found {
        var notes: [FeedNote] = []
        /// Which accounts reposted, liked or bookmarked each note.
        var givers: [String: Set<String>] = [:]
    }

    /// Old notes relays sent since, in the order they came.
    @Published private(set) var older: [[FeedNote]] = []
    /// Relays are still being asked.
    @Published private(set) var isFetchingOlder = false
    /// `Found.givers`, and the same for `older`.
    private(set) var givers: [String: Set<String>] = [:]

    private var kept: (accounts: [String], at: Date, found: Found)?
    private var inFlight: (accounts: [String], task: Task<Local, Never>)?
    private var olderTask: Task<Void, Never>?
    private var accounts: [String] = []
    private var askedAt: [String: Date] = [:]
    /// Kept through `forget`: see `NewestLists`.
    private var newestList = VaultOwnStuff.NewestLists()
    private var listWatch: AnyCancellable?

    /// `BookmarkService` drops its list on an account switch, so each one it
    /// reads or publishes is kept here as it comes in.
    private init() {
        listWatch = BookmarkService.shared.$list.compactMap { $0 }.sink { [weak self] list in
            MainActor.assumeIsolated { self?.keep(list) }
        }
    }

    private func keep(_ list: NostrEvent) {
        newestList.keep(pubkey: list.pubkey, createdAt: list.created_at, tags: list.tags)
    }

    /// Every note `accounts` (lowercased hex) reposted, liked or bookmarked
    /// that this device holds, each once.
    func notes(accounts: [String], relayURL: URL?) async -> Found {
        if accounts != self.accounts { forget(); self.accounts = accounts }
        if let kept, isReady(accounts: accounts) { return kept.found }
        let task: Task<Local, Never>
        if let inFlight, inFlight.accounts == accounts {
            task = inFlight.task
        } else {
            task = Task { await Self.read(accounts: accounts, relayURL: relayURL) }
            inFlight = (accounts, task)
        }
        let local = await task.value
        local.lists.forEach(keep)
        // Another search waiting on the same read got here first.
        guard inFlight?.task == task else { return local.found }
        inFlight = nil
        // The relay is still starting: nothing was read, so nothing is kept.
        guard relayURL != nil else { return local.found }
        kept = (accounts, Date(), local.found)
        for (id, who) in local.found.givers { givers[id, default: []].formUnion(who) }
        fetchOlder(local)
        return local.found
    }

    /// Whether the next `notes` answers from memory, with nothing to wait for.
    func isReady(accounts: [String]) -> Bool {
        guard let kept else { return false }
        return kept.accounts == accounts && Date().timeIntervalSince(kept.at) < 60
    }

    private func forget() {
        olderTask?.cancel()
        olderTask = nil
        inFlight = nil
        kept = nil
        older = []
        givers = [:]
        askedAt = [:]
        isFetchingOlder = false
    }

    // MARK: - This device

    private struct Local {
        var found = Found()
        /// Public ids by account, whether held or not.
        var wanted: [String: [String]] = [:]
        /// The liked and reposted ones of `wanted`, without the bookmarks.
        var liked: [String: [String]] = [:]
        /// Public bookmarks by account: every note, and the articles this
        /// device doesn't hold.
        var bookmarked: [String: [BookmarkList.Entry]] = [:]
        /// The bookmark lists on this device.
        var lists: [NostrEvent] = []
        /// When each account's bookmark list on this device was made.
        var listAt: [String: Int64] = [:]
        var held = Set<String>()
        /// What `LikedNoteCache` has, by account.
        var cached: [String: [NostrEvent]] = [:]
    }

    private static func read(accounts: [String], relayURL: URL?) async -> Local {
        var local = Local()
        guard let relayURL, !accounts.isEmpty else { return local }
        let base = relayURL.absoluteString
        let nostr = NostrService.shared

        var pointers: [VaultOwnStuff.Pointer] = []
        for kind in VaultOwnStuff.pointerKinds {
            let events = await VaultOwnStuff.everyPage(id: { (e: NostrEvent) in e.id }, createdAt: { $0.created_at }) { until in
                await nostr.vaultAccountEvents(
                    filter: LocalRelaySearchPlan.pageFilter(kind: kind, until: until, authors: accounts), from: [base])
            }
            pointers += events.map {
                .init(id: $0.id, pubkey: $0.pubkey, createdAt: $0.created_at, kind: $0.kind, tags: $0.tags, content: $0.content)
            }
        }
        let lists = await nostr.vaultAccountEvents(
            filter: ["kinds": [BookmarkList.kind], "authors": accounts, "limit": 200], from: [base])
        local.lists = lists

        let all = pointers
        let targets = await Task.detached(priority: .userInitiated) {
            VaultOwnStuff.targets(of: all, accounts: Set(accounts))
        }.value
        local.wanted = targets.wanted
        local.liked = targets.wanted
        local.found.givers = targets.givers

        // Bookmarks: everyone's public list. Private ones only where that
        // account already opened them; nothing here decrypts or asks a signer.
        let bookmarks = BookmarkService.shared
        var hidden: [String: [BookmarkList.Entry]] = [:]
        var articles: [String: [BookmarkList.Entry]] = [:]
        for account in accounts {
            var newest = lists.filter { $0.pubkey.lowercased() == account }.max { $0.created_at < $1.created_at }
            if let live = bookmarks.list, live.pubkey.lowercased() == account,
               live.created_at > (newest?.created_at ?? 0) { newest = live }
            local.listAt[account] = newest?.created_at
            for entry in BookmarkList.entries(newest?.tags ?? []) {
                if case .event(let id) = entry {
                    local.bookmarked[account, default: []].append(entry)
                    local.wanted[account, default: []].append(id)
                    local.found.givers[id, default: []].insert(account)
                } else {
                    articles[account, default: []].append(entry)
                }
            }
            hidden[account] = bookmarks.openedPrivate[account] ?? []
        }

        var events: [String: NostrEvent] = [:]
        let hiddenIDs = hidden.values.joined().compactMap { entry -> String? in
            if case .event(let id) = entry { return id } else { return nil }
        }
        let carried = Set(targets.carried.map(\.id))
        let ids = Set(local.wanted.values.joined()).union(hiddenIDs).subtracting(carried)
        for event in await heldHere(Array(ids), base: base) { events[event.id] = event }
        for account in accounts {
            let cached = await LikedNoteCache.shared.notes(of: account)
            local.cached[account] = cached
            // Un-liked since: left out.
            let still = Set(local.wanted[account] ?? [])
            for event in cached where still.contains(event.id) && events[event.id] == nil { events[event.id] = event }
        }

        // Articles go by address, from this device only.
        let routes = [base, base + "/feed", base + "/inbox"]
        for account in accounts {
            let open = articles[account] ?? []
            let closed = (hidden[account] ?? []).filter { $0.coordinate != nil }
            if !open.isEmpty || !closed.isEmpty {
                let found = await bookmarks.fetch(open + closed, from: routes)
                for event in found.values {
                    events[event.id] = event
                    local.found.givers[event.id, default: []].insert(account)
                }
                local.bookmarked[account, default: []] += open.filter { found[$0] == nil }
            }
            for entry in hidden[account] ?? [] {
                if let note = bookmarks.openedPrivateNotes[account]?[entry] {
                    events[note.id] = events[note.id] ?? note
                    local.found.givers[note.id, default: []].insert(account)
                } else if case .event(let id) = entry {
                    local.found.givers[id, default: []].insert(account)
                }
            }
        }

        local.found.notes = targets.carried.map(note) + events.values.map(note)
        local.held = carried.union(events.keys)
        return local
    }

    /// The notes with `ids` this device holds: its Vault and inbox in one
    /// read, then the feed store for the rest, a few chunks at once.
    private static func heldHere(_ ids: [String], base: String) async -> [NostrEvent] {
        var found = await inChunks(ids, of: 500, atOnce: 2) { chunk in
            await NostrService.shared.vaultAccountEvents(filter: ["ids": chunk, "limit": chunk.count],
                                                         from: [base, base + "/inbox"])
        }
        let have = Set(found.map(\.id))
        // A limit of its own: without one the store answers 250 at most.
        found += await inChunks(ids.filter { !have.contains($0) }, of: 250, atOnce: 3) { chunk in
            await NostrService.shared.fetchEvents(filter: ["ids": chunk, "limit": chunk.count],
                                                  from: [base + "/feed"], includeLoopback: true)
        }
        return found
    }

    private static func inChunks(_ ids: [String], of size: Int, atOnce: Int,
                                 read: @escaping @Sendable ([String]) async -> [NostrEvent]) async -> [NostrEvent] {
        var waiting = VaultOwnStuff.chunks(ids, of: size)[...]
        return await withTaskGroup(of: [NostrEvent].self) { group in
            for _ in 0..<atOnce { if let next = waiting.popFirst() { group.addTask { await read(next) } } }
            var out: [NostrEvent] = []
            for await part in group {
                out += part
                if let next = waiting.popFirst() { group.addTask { await read(next) } }
            }
            return out
        }
    }

    // MARK: - From relays

    /// Asks relays for the public ones this device doesn't hold, one account
    /// at a time and only on that account's relays. Private bookmarks are
    /// never asked for here.
    private func fetchOlder(_ local: Local) {
        guard olderTask == nil else { return }
        let accounts = accounts
        olderTask = Task { [weak self] in
            for account in accounts {
                guard let self, !Task.isCancelled else { return }
                await self.fetchOlder(local, account: account)
            }
            guard let self, !Task.isCancelled else { return }
            self.isFetchingOlder = false
            self.olderTask = nil
        }
    }

    private func fetchOlder(_ local: Local, account: String) async {
        let relays = Self.relays(for: account)
        guard !relays.isEmpty else { return }

        // The list may have been changed on another device, or here since the
        // read. A bookmark the newer one doesn't show as public may be private
        // now, so it is not asked for.
        let lists = await NostrService.shared.fetchEvents(
            filter: ["kinds": [BookmarkList.kind], "authors": [account], "limit": 5], from: relays)
        guard !Task.isCancelled else { return }
        lists.filter { $0.pubkey.lowercased() == account }.forEach(keep)
        for case .event(let id) in newestList.newer(for: account, than: local.listAt[account]) ?? [] {
            givers[id, default: []].insert(account)
        }
        /// By the newest list known right now.
        func toAsk() -> (ids: [String], articles: [BookmarkList.Entry]) {
            VaultOwnStuff.toAsk(liked: local.liked[account] ?? [], bookmarked: local.bookmarked[account] ?? [],
                                newer: newestList.newer(for: account, than: local.listAt[account]))
        }
        let (ids, articles) = toAsk()

        var seen = Set<String>()
        let missing = VaultOwnStuff.toFetch(ids.filter { seen.insert($0).inserted }, held: local.held,
                                            askedAt: askedAt, now: Date())
        var fetched: [NostrEvent] = []
        if !missing.isEmpty || !articles.isEmpty { isFetchingOlder = true }
        var waiting = missing[...]
        await withTaskGroup(of: (asked: [String], notes: [NostrEvent]).self) { group in
            func next(allowed: Set<String>) {
                guard let chunk = VaultOwnStuff.nextToAsk(&waiting, of: 100, allowed: allowed) else { return }
                group.addTask {
                    let answer = await NostrService.shared.fetchEvents(filter: ["ids": chunk, "limit": chunk.count], from: relays)
                    let wanted = Set(chunk)
                    return (chunk, answer.filter { wanted.contains($0.id) })
                }
            }
            for _ in 0..<3 { next(allowed: Set(toAsk().ids)) }
            for await part in group {
                guard !Task.isCancelled else { return }
                for id in part.asked { askedAt[id] = Date() }
                fetched += part.notes
                if !part.notes.isEmpty { older.append(part.notes.map(Self.note)) }
                next(allowed: Set(toAsk().ids))
            }
        }
        guard !Task.isCancelled else { return }
        // One kind and author at a time, which `fetch` asks for in one request.
        let groups = Dictionary(grouping: articles) { $0.coordinate.map { "\($0.kind):\($0.pubkey)" } ?? "" }
        for group in groups.values {
            var left = group[...]
            guard let open = VaultOwnStuff.nextToAsk(&left, of: group.count, allowed: Set(toAsk().articles)) else { continue }
            let found = await BookmarkService.shared.fetch(open, from: relays)
            guard !Task.isCancelled else { return }
            for event in found.values { givers[event.id, default: []].insert(account) }
            if !found.isEmpty { older.append(found.values.map(Self.note)) }
        }

        // What the cache holds and what came now, without anything un-liked.
        let cached = local.cached[account] ?? []
        let still = Set(ids)
        let kept = cached.filter { still.contains($0.id) }
        if !fetched.isEmpty || kept.count != cached.count {
            await LikedNoteCache.shared.save(kept + fetched, of: account)
        }
    }

    /// The account's own relays, then a few read relays.
    private static func relays(for account: String) -> [String] {
        var seen = Set<String>()
        return (NostrService.ownListRelays(for: account) + ConfigService.shared.config.readRelays.prefix(3))
            .filter { !NostrService.isLoopbackRelay($0) && seen.insert($0.lowercased()).inserted }
    }

    // MARK: - Notes

    private nonisolated static func note(_ event: NostrEvent) -> FeedNote {
        FeedNote(id: event.id, pubkey: event.pubkey, content: event.content,
                 createdAt: event.createdAtDate, tags: event.tags, kind: event.kind)
    }

    private nonisolated static func note(_ carried: VaultOwnStuff.Embedded) -> FeedNote {
        FeedNote(id: carried.id, pubkey: carried.pubkey, content: carried.content,
                 createdAt: Date(timeIntervalSince1970: TimeInterval(carried.createdAt)),
                 tags: carried.tags, kind: carried.kind)
    }
}
