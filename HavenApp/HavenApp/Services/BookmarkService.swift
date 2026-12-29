import Foundation

/// The active account's bookmarks (kind 10003): whether a note is one, the
/// tap that adds, removes or moves it between public and private, and what
/// the Bookmarks page lists. Reads the newest list from this device's vault
/// and the account's relays; every change goes through
/// `NostrService.publishMergedList`, the path the other lists use. Twin of Android `BookmarkService.kt`.
@MainActor
final class BookmarkService: ObservableObject {
    static let shared = BookmarkService()

    /// The newest list known for `author`; nil when there is none yet.
    @Published private(set) var list: NostrEvent?
    @Published private(set) var author = ""
    @Published private(set) var saving: Set<BookmarkList.Entry> = []
    /// The private bookmarks of `list`, newest first, decrypted once per list version.
    @Published private(set) var privateList: [BookmarkList.Entry] = []
    /// The list couldn't be read: no relay answered, so "none" isn't known.
    @Published private(set) var loadFailed = false
    /// `list` has private bookmarks that couldn't be opened here.
    @Published private(set) var privateUnreadable = false
    private var privateSet: Set<BookmarkList.Entry> { Set(privateList) }
    /// Private bookmarks already opened since launch, by account, and the
    /// notes read for them. In memory only: the Vault's search covers every
    /// account but opens nobody's private list itself.
    private(set) var openedPrivate: [String: [BookmarkList.Entry]] = [:]
    private(set) var openedPrivateNotes: [String: [BookmarkList.Entry: NostrEvent]] = [:]
    /// The list version `privateList` is of, and whether it could be opened.
    private var privateOf: String?
    private var privateOpened = false
    /// The last list this device signed, per account: a relay may not have
    /// it yet when the next tap asks for the newest one.
    private var signed: [String: NostrEvent] = [:]
    /// One edit at a time, each on the list the last one published.
    private var lastEdit: Task<Void, Never>?
    private var loadedAt: Date = .distantPast
    private var inFlight: Task<Void, Never>?

    private init() {}

    private var config: HavenConfig { ConfigService.shared.config }
    private var activeNpub: String { config.activeAccountNpub.isEmpty ? config.ownerNpub : config.activeAccountNpub }

    /// Where the list is read from: this device's vault first, then the
    /// account's own relays and a few read relays.
    private func sources(for hex: String) -> [String] {
        var urls = [config.nostrURL] + NostrService.ownListRelays(for: hex) + Array(config.readRelays.prefix(3))
        var seen = Set<String>()
        urls = urls.filter { seen.insert($0).inserted }
        return urls
    }

    /// Reads the newest list again when it is older than five minutes or the
    /// account changed (`force` always). Rows call this as they appear, so
    /// one read in flight serves them all.
    func refresh(force: Bool = false) async {
        let hex = ConfigService.shared.activeAccountHexPubkey
        guard !hex.isEmpty else { list = nil; author = ""; closePrivate(); return }
        if !force && hex == author && Date().timeIntervalSince(loadedAt) < 300 { return }
        if let inFlight, hex == author { await inFlight.value; if !force { return } }
        if hex != author { list = nil; loadFailed = false; closePrivate() }
        author = hex
        let task = Task { await read(hex, retryPrivate: force) }
        inFlight = task
        await task.value
        if inFlight == task { inFlight = nil }
    }

    private func read(_ hex: String, retryPrivate: Bool) async {
        let found = await NostrService.shared.fetchEvents(
            filter: ["kinds": [BookmarkList.kind], "authors": [hex], "limit": 5],
            from: sources(for: hex), includeLoopback: true)
        guard author == hex else { return }
        var newest = found.filter { $0.pubkey == hex && $0.kind == BookmarkList.kind }
            .max { $0.created_at != $1.created_at ? $0.created_at < $1.created_at : $0.id > $1.id }
        // Nothing found is also what a read nobody answered gives: asked
        // again in a way that tells the two apart.
        var unanswered = false
        if newest == nil, list == nil {
            let lookup = await NostrService.shared.lookupNewestReplaceable(
                kind: BookmarkList.kind, for: hex, alsoAsk: NostrService.ownListRelays(for: hex))
            guard author == hex else { return }
            newest = lookup.event
            unanswered = lookup.event == nil && lookup.answered == 0
        }
        loadFailed = unanswered && list == nil
        if let newest, newest.created_at >= (list?.created_at ?? 0) { list = newest }
        loadedAt = Date()
        await openPrivate(retry: retryPrivate)
    }

    private func closePrivate() { privateList = []; privateOf = nil; privateOpened = false; privateUnreadable = false }

    /// Decrypts the private part of `list` when it changed, so the menu can
    /// say it is a private bookmark. `retry`: also when this version couldn't
    /// be opened before (the signer was away).
    private func openPrivate(retry: Bool = false) async {
        guard let list else { closePrivate(); return }
        guard privateOf != list.id || (retry && !privateOpened) else { return }
        let entries = await decryptPrivate(list)
        guard self.list?.id == list.id else { return }
        privateList = entries ?? []
        privateOpened = entries != nil
        if let entries { openedPrivate[list.pubkey.lowercased()] = entries }
        privateUnreadable = entries == nil
        privateOf = list.id
    }

    func entry(for note: FeedNote) -> BookmarkList.Entry {
        BookmarkList.entry(id: note.id, pubkey: note.pubkey, kind: note.kind, tags: note.tags)
    }

    func isBookmarked(_ note: FeedNote) -> Bool { menuState(note) == .remove }

    /// What the note's bookmark control offers (BookmarkList.menuState).
    func menuState(_ note: FeedNote) -> BookmarkList.MenuState {
        guard author == ConfigService.shared.activeAccountHexPubkey, let list else { return .add }
        return BookmarkList.menuState(publicTags: list.tags, privateEntries: privateOf == list.id ? privateSet : [], entry(for: note))
    }

    /// The plain bookmark tap: adds or removes `note` publicly. Nothing for
    /// a private bookmark, whose controls name what they do.
    func toggle(_ note: FeedNote) {
        switch menuState(note) {
        case .add: change(note, .add)
        case .remove: change(note, .remove)
        case .privately: return
        }
    }

    /// Makes `change` to `note` on the newest list fetched now; says how it
    /// went in a toast. Never runs for a read-only sign-in.
    func change(_ note: FeedNote, _ change: BookmarkList.Change) {
        guard ConfigService.shared.activeAccountCanSign else { return }
        let hex = ConfigService.shared.activeAccountHexPubkey
        let npub = activeNpub
        let entry = entry(for: note)
        guard !hex.isEmpty, !saving.contains(entry) else { return }
        saving.insert(entry)
        let previous = lastEdit
        lastEdit = Task {
            await previous?.value
            var outcome = await publish(entry, change, author: hex, signAsNpub: npub)
            // The last tap is still on its way to the relays: ask again.
            for _ in 0..<3 where outcome == .relaysBehind {
                try? await Task.sleep(for: .seconds(1.5))
                outcome = await publish(entry, change, author: hex, signAsNpub: npub)
            }
            // Send it again and keep it: taps are refused until the relays have
            // it or something newer, or the next one would undo it for good.
            if outcome == .relaysBehind, let mine = signed[hex] { NostrService.shared.postEvent(mine) }
            saving.remove(entry)
            show(outcome, of: change)
        }
    }

    private enum Outcome { case saved, alreadyPrivate, cannotOpen, cannotSeal, relaysBehind, notPublished }

    /// Publishes the list with `change` made, through publishMergedList: the
    /// newest list the account's own relays agree on is the base, and when the
    /// private part can't be opened or encrypted nothing is signed.
    private func publish(_ entry: BookmarkList.Entry, _ change: BookmarkList.Change, author hex: String,
                         signAsNpub npub: String) async -> Outcome {
        var edited: BookmarkList.Edited?
        var behind = false
        let event = await NostrService.shared.publishMergedList(kind: BookmarkList.kind, author: hex, signAsNpub: npub,
                                                                skipIfUnchanged: true) { published in
            // Building on a copy older than the one signed here would undo the last tap.
            if let mine = signed[hex], mine.created_at > (published?.created_at ?? 0) {
                behind = true
                return (published?.tags ?? [], published?.content ?? "")
            }
            let result = await BookmarkList.edited(
                tags: published?.tags ?? [], content: published?.content ?? "", entry, change,
                checkedNotPrivate: published != nil && privateOpened && privateOf == published?.id && !privateSet.contains(entry),
                decrypt: { try await MuteListStore.decryptToSelf($0, me: hex, nip04: $1) },
                encrypt: { try await MuteListStore.encryptToSelf($0, me: hex, nip04: $1) })
            edited = result
            guard case .list(let tags, let content) = result else {
                return (published?.tags ?? [], published?.content ?? "")
            }
            return (tags, content)
        }
        if behind { return .relaysBehind }
        switch edited {
        case nil: return .notPublished
        case .alreadyPrivate: await refresh(force: true); return .alreadyPrivate
        case .cannotOpen: return .cannotOpen
        case .cannotSeal: return .cannotSeal
        case .unchanged, .list: break
        }
        if let event, event.pubkey == hex, event.kind == BookmarkList.kind {
            if case .list = edited { signed[hex] = event }
            if author == hex, event.created_at >= (list?.created_at ?? 0) {
                list = event
                loadedAt = Date()
                await openPrivate()
            }
            return .saved
        }
        return edited == .unchanged ? .saved : .notPublished
    }

    private func show(_ outcome: Outcome, of change: BookmarkList.Change) {
        let failed: String
        switch outcome {
        case .saved:
            let (icon, message): (String, String)
            switch change {
            case .add: (icon, message) = ("bookmark.fill", "Bookmarked")
            case .remove: (icon, message) = ("bookmark.slash", "Bookmark removed")
            case .makePrivate: (icon, message) = ("lock.fill", "Bookmarked privately")
            case .makePublic: (icon, message) = ("bookmark.fill", "Bookmark is public now")
            case .removePrivate: (icon, message) = ("bookmark.slash", "Private bookmark removed")
            }
            ActionToastManager.shared.show(icon: icon, message: message)
            return
        case .alreadyPrivate:
            ActionToastManager.shared.show(icon: "lock.fill", message: "Already bookmarked privately")
            return
        case .cannotOpen: failed = "Your private bookmarks couldn't be opened, so nothing was changed"
        case .cannotSeal: failed = "Your signer couldn't encrypt the bookmark, so nothing was changed"
        case .relaysBehind: failed = "Bookmark not saved: your relays don't have your last change yet. Try again in a moment"
        case .notPublished: failed = "Bookmark not saved: your relays or your signer didn't answer"
        }
        ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill", message: failed, tone: .error)
    }

    /// The public bookmarks, newest first.
    var publicEntries: [BookmarkList.Entry] { BookmarkList.entries(list?.tags ?? []) }

    /// The private bookmarks, newest first; empty when there are none or
    /// they can't be opened here.
    func privateEntries() async -> [BookmarkList.Entry] {
        await openPrivate(retry: true)
        return privateList
    }

    /// `list`'s private bookmarks, decrypted with the active account's key;
    /// nil when they can't be opened here.
    private func decryptPrivate(_ list: NostrEvent) async -> [BookmarkList.Entry]? {
        guard !list.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        guard list.pubkey == ConfigService.shared.activeAccountHexPubkey else { return nil }
        let nip04 = list.content.contains("?iv=")
        guard let plain = try? await MuteListStore.decryptToSelf(list.content, me: list.pubkey, nip04: nip04),
              let tags = BookmarkList.privateTags(opened: plain) else { return nil }
        return BookmarkList.entries(tags)
    }

    /// The events behind `entries`, by entry. Public ones from the vault and
    /// the relays; private ones (`privately`, and any in `privateSet`) from
    /// this device's vault first, then only the ids it lacks from the
    /// account's own relays (`BookmarkList.privateLookupRelays`).
    func events(for entries: [BookmarkList.Entry], privately: Set<BookmarkList.Entry> = []) async -> [BookmarkList.Entry: NostrEvent] {
        let hex = author
        let parts = BookmarkList.split(entries, privately: privately.union(privateSet))
        var out = await fetch(parts.shared, from: sources(for: hex))
        guard !parts.hidden.isEmpty else { return out }
        let local = await fetch(parts.hidden, from: [config.nostrURL])
        out.merge(local) { held, new in held.created_at >= new.created_at ? held : new }
        let missing = parts.hidden.filter { local[$0] == nil }
        let own = BookmarkList.privateLookupRelays(own: NostrService.ownListRelays(for: hex), local: config.nostrURL)
        if !missing.isEmpty, !own.isEmpty {
            out.merge(await fetch(missing, from: own)) { held, new in held.created_at >= new.created_at ? held : new }
        }
        let hidden = Set(parts.hidden)
        openedPrivateNotes[hex.lowercased(), default: [:]].merge(out.filter { hidden.contains($0.key) }) { _, new in new }
        return out
    }

    func fetch(_ entries: [BookmarkList.Entry], from urls: [String]) async -> [BookmarkList.Entry: NostrEvent] {
        var out: [BookmarkList.Entry: NostrEvent] = [:]
        guard !entries.isEmpty, !urls.isEmpty else { return out }
        let ids = entries.compactMap { if case .event(let id) = $0 { return id } else { return nil } }
        for chunk in stride(from: 0, to: ids.count, by: 100).map({ Array(ids[$0..<min($0 + 100, ids.count)]) }) {
            for event in await NostrService.shared.fetchEvents(filter: ["ids": chunk], from: urls, includeLoopback: true)
            where chunk.contains(event.id) {
                out[.event(event.id)] = event
            }
        }
        // Addresses grouped by kind and author; a filter matches every
        // combination of its values, so each result is checked against a wanted coordinate.
        let wanted = Set(entries.filter { $0.coordinate != nil })
        let groups = Dictionary(grouping: wanted.compactMap { $0.coordinate }, by: { "\($0.kind):\($0.pubkey)" })
        for (_, coords) in groups {
            guard let first = coords.first else { continue }
            let found = await NostrService.shared.fetchEvents(
                filter: ["kinds": [first.kind], "authors": [first.pubkey], "#d": coords.map(\.d)],
                from: urls, includeLoopback: true)
            for event in found {
                let key = BookmarkList.entry(id: event.id, pubkey: event.pubkey, kind: event.kind, tags: event.tags)
                guard wanted.contains(key) else { continue }
                if let held = out[key], held.created_at >= event.created_at { continue }
                out[key] = event
            }
        }
        return out
    }
}
