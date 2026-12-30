import Combine
import Foundation

/// The posts of the Groups feed: what the one chosen relay keeps, newest
/// first, and nothing else. Saved posts show at once, then the relay's own
/// come in on a single connection (`GroupsFeedLine`). Checking signatures,
/// filtering and sorting happen in `GroupsFeedBook` off the main thread, and
/// a burst is drawn a few times a second at most. Posts newer than the one
/// you are reading wait until you are back at the top.
///
/// Filtered by your Web of Trust like Global and the Relays feed. Names,
/// pictures and reactions still come the usual way.
@MainActor
final class GroupsFeedModel: ObservableObject {
    static let shared = GroupsFeedModel()

    enum Phase: Equatable {
        case loading, ready
        /// The relay is on your Never Connect list: nothing is dialled.
        case neverConnect
        case failed(RelayReadStatus)
    }

    @Published private(set) var notes: [FeedNote] = []
    @Published private(set) var media: [FeedNote] = []
    @Published private(set) var phase = Phase.loading
    @Published private(set) var loadingOlder = false
    /// New posts above the one you are reading.
    @Published private(set) var waiting = 0
    /// The relay has posts, but only from people outside your web.
    @Published private(set) var onlyHidden = false

    /// The address the posts on screen came from.
    private(set) var address = ""
    private var relay = ""
    private var account = ""
    private var line: GroupsFeedLine?
    private var book: GroupsFeedBook?
    /// Relays opened since launch, so going back to one is instant.
    private var kept: [(book: GroupsFeedBook, shown: GroupsFeedBook.Shown)] = []
    private var latest = GroupsFeedBook.Shown()
    private var end = FeedPageEnd()
    private var headDone = false
    private var dialled = Date.distantPast
    /// Refreshes asked on the open line, and the last one answered.
    private var asking = 0
    private var answered = 0
    private var generation = 0
    private var page = 0
    private var autoPages = 0
    private var wantsMedia = false
    private var atTop = true
    private var leaving: Task<Void, Never>?
    private var lookups = GroupsFeedLookups()
    private let queue = DispatchQueue(label: "nv.groups-feed", qos: .userInitiated)
    private let pending = GroupsFeedPending()

    private enum Sub { static let head = "gf-new", live = "gf-live", older = "gf-old-", find = "gf-find-" }

    private static let keptRelays = 6
    /// How long the line stays after the feed left the screen, so a look at a profile doesn't dial again.
    private static let linger: UInt64 = 15_000_000_000

    private init() {
        // Never Connect changed: stop, or start again.
        NotificationCenter.default.addObserver(forName: RelayBlocklist.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { GroupsFeedModel.shared.blocklistChanged() }
        }
    }

    // MARK: - Opening

    /// Shows `address` (the relay, or one of its special feeds).
    func start(relay: String, address: String, account: String) {
        leaving?.cancel()
        leaving = nil
        guard address != self.address || account != self.account || line == nil else { return }
        let same = address == self.address && account == self.account && book != nil
        if account != self.account { kept = [] }
        close()
        generation += 1
        self.relay = relay
        self.address = address
        self.account = account
        end = FeedPageEnd()
        headDone = false
        autoPages = 0
        guard !RelayBlocklist.isBlocked(address) else {
            book = nil
            show(.init(), fresh: true)
            phase = .neverConnect
            return
        }
        if same {
            // Back on it: what is on screen stays.
        } else if let at = kept.firstIndex(where: { $0.book.address == address }) {
            let entry = kept.remove(at: at)
            kept.insert(entry, at: 0)
            book = entry.book
            show(entry.shown, fresh: true)
            regate()
        } else {
            let fresh = GroupsFeedBook(address: address, account: account, gate: gate())
            book = fresh
            kept.insert((fresh, .init()), at: 0)
            if kept.count > Self.keptRelays { kept.removeLast() }
            show(.init(), fresh: true)
            // Queued ahead of anything the relay says.
            queue.async { [weak self] in
                let saved = fresh.load()
                guard !saved.isEmpty else { return }
                self?.publish(fresh, raw: saved)
            }
        }
        phase = latest.notes.isEmpty && latest.media.isEmpty ? .loading : .ready
        connect()
    }

    private func connect() {
        guard let book else { return }
        let gen = generation
        queue.async { book.beginPage() }
        let line = GroupsFeedLine(address: address, queue: queue) { [weak self] sub, frame in
            self?.take(sub, frame, book: book, generation: gen)
        } onFailed: { [weak self] in
            guard let self, self.generation == gen else { return }
            self.gaveUp(.failed)
        }
        self.line = line
        dialled = Date()
        line.keep(Sub.head, GroupsFeedRules.newest())
        if address == relay { line.keep(Sub.live, RelayServiceRules.liveFilters) }
        line.open()
        // Never spin forever on a relay that doesn't answer.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.generation == gen, !self.headDone else { return }
            self.gaveUp(.noAnswer)
        }
    }

    /// Off screen: the line closes a little later, the posts stay.
    func leave() {
        guard leaving == nil, line != nil else { return }
        leaving = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.linger)
            guard !Task.isCancelled else { return }
            self?.leaving = nil
            self?.close()
        }
    }

    private func close() {
        line?.close()
        line = nil
        generation += 1
        loadingOlder = false
        lookups.end()
    }

    /// Pull to refresh, or back on the feed: asked again on the line that is
    /// open. A new one only when it is down or doesn't answer.
    func refresh() {
        guard let line else { return reload() }
        // Still opening: that is the refresh.
        if !headDone, Date().timeIntervalSince(dialled) < 10 { return }
        guard line.isOpen, headDone else { return reload() }
        asking += 1
        let (gen, ask) = (generation, asking)
        line.renew(Sub.head)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.generation == gen, self.asking == ask, self.answered < ask else { return }
            self.reload()
        }
    }

    /// Try again: a new line, what is on screen stays.
    func reload() {
        guard !address.isEmpty else { return }
        close()
        let (relay, address, account) = (relay, address, account)
        if notes.isEmpty { phase = .loading }
        start(relay: relay, address: address, account: account)
    }

    private func blocklistChanged() {
        guard !address.isEmpty else { return }
        let blocked = RelayBlocklist.isBlocked(address)
        if blocked, phase != .neverConnect {
            close()
            kept.removeAll { $0.book.address == address }
            book = nil
            show(.init(), fresh: true)
            phase = .neverConnect
        } else if !blocked, phase == .neverConnect {
            start(relay: relay, address: address, account: account)
        }
    }

    // MARK: - What comes in (on `queue`)

    nonisolated private func take(_ sub: String, _ frame: GroupsFeedLine.Frame, book: GroupsFeedBook, generation gen: Int) {
        switch frame {
        case .event(let event):
            if sub == Sub.live {
                guard event["kind"] as? Int == LiveAnnouncement.kind, NostrEventVerifier.isValid(event) else { return }
                DispatchQueue.main.async { GroupsFeedLive.shared.heard(event, on: book.address) }
            } else if sub.hasPrefix(Sub.find) {
                guard NostrEventVerifier.isValid(event) else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.lookups.found(event)
                }
            } else if let new = book.add(event, page: sub == Sub.head) {
                pending.raw.append(new)
                publishSoon(book)
            }
        case .end, .closed:
            var refused: String?
            if case .closed(let why) = frame { refused = why }
            if sub == Sub.head {
                if refused == nil {
                    book.endPage()
                    book.beginPage()
                    book.save()
                }
                publish(book, raw: [])
            } else if sub.hasPrefix(Sub.older) {
                publish(book, raw: [])
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == gen else { return }
                self.ended(sub, refused: refused)
            }
        }
    }

    /// A burst is drawn a few times a second, not once per post.
    nonisolated private func publishSoon(_ book: GroupsFeedBook) {
        let scheduled = pending.book != nil
        pending.book = book
        guard !scheduled else { return }
        queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, let book = self.pending.book else { return }
            self.publish(book, raw: [])
        }
    }

    nonisolated private func publish(_ book: GroupsFeedBook, raw: [(FeedNote, String)]) {
        pending.book = nil
        let shown = book.shown()
        let new = raw + pending.raw
        pending.raw = []
        DispatchQueue.main.async { [weak self] in
            // For reposting them, as the other feeds keep theirs.
            for (note, json) in new { FeedService.shared.cacheRawEvent(id: note.id, json: json) }
            guard let self, self.book === book else { return }
            self.show(shown, fresh: false)
        }
    }

    // MARK: - On screen

    private func show(_ next: GroupsFeedBook.Shown, fresh: Bool) {
        latest = next
        if let at = kept.firstIndex(where: { $0.book === book }) { kept[at].shown = next }
        let hold = fresh ? 0 : GroupsFeedRules.waiting(next.notes.map(\.id), showing: notes.first?.id, atTop: atTop || wantsMedia)
        let list = hold == 0 ? next.notes : Array(next.notes[hold...])
        if waiting != hold { waiting = hold }
        if list.count != notes.count || !zip(list, notes).allSatisfy({ $0.id == $1.id }) { notes = list }
        if next.media.count != media.count || !zip(next.media, media).allSatisfy({ $0.id == $1.id }) { media = next.media }
        let hidden = next.notes.isEmpty && next.media.isEmpty && next.hidden > 0
        if onlyHidden != hidden { onlyHidden = hidden }
        if !(next.notes.isEmpty && next.media.isEmpty), phase != .ready { phase = .ready }
        guard !fresh, address == relay else { return }
        GroupsFeedStore.shared.found(next, complete: headDone && end.reached, on: relay)
    }

    /// The list's place, from the feed: at the top the waiting posts go in.
    func isAtTop(_ now: Bool) {
        guard now != atTop else { return }
        atTop = now
        if now, waiting > 0 { showWaiting() }
    }

    /// The pill, after its jump to the top: they go in on arrival
    /// (`isAtTop`). Put in with the jump, new rows hold the list where it is
    /// and the jump is lost. In any case after a moment.
    func showWaitingAtTop() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, self.waiting > 0 else { return }
            self.showWaiting()
        }
    }

    private func showWaiting() {
        waiting = 0
        notes = latest.notes
    }

    private func ended(_ sub: String, refused: String?) {
        if sub == Sub.live { GroupsFeedLive.shared.listed(on: address); return }
        if sub.hasPrefix(Sub.find) { line?.done(sub); lookups.ended(sub); return }
        if sub == Sub.head {
            answered = asking
            if let refused { gaveUp(.closed(reason: refused)); return }
            headDone = true
            queue.async { [weak self, book] in
                let empty = book?.isEmpty != false
                DispatchQueue.main.async {
                    guard let self, self.book === book else { return }
                    if empty { self.end.pageDone(added: 0, answered: 1, asked: 1) }
                    self.phase = .ready
                    if self.address == self.relay { GroupsFeedStore.shared.found(self.latest, complete: empty, on: self.relay) }
                    self.loadMoreIfSparse()
                }
            }
            return
        }
        guard sub == Sub.older + String(page) else { return }
        line?.done(sub)
        let before = countBefore
        queue.async { [weak self, book] in
            let count = book?.count ?? 0
            DispatchQueue.main.async {
                guard let self, self.book === book else { return }
                self.loadingOlder = false
                self.end.pageDone(added: count - before, answered: refused == nil ? 1 : 0, asked: 1)
                if self.end.reached, self.address == self.relay {
                    GroupsFeedStore.shared.found(self.latest, complete: true, on: self.relay)
                }
                self.loadMoreIfSparse()
            }
        }
    }

    private func gaveUp(_ why: RelayReadStatus) {
        // Saved posts stay up; the line keeps trying.
        if notes.isEmpty && media.isEmpty { phase = .failed(why) }
        loadingOlder = false
    }

    // MARK: - Older posts

    private var countBefore = 0

    /// Call as each row shows: near the end, the next older page.
    func rowAppeared(_ id: String, in list: [FeedNote]) {
        guard list.suffix(6).contains(where: { $0.id == id }) else { return }
        autoPages = 0
        loadOlder()
    }

    func showing(media: Bool) {
        wantsMedia = media
        autoPages = 0
        loadMoreIfSparse()
    }

    /// Too little to scroll (Media on a chatty relay, or your web hides most): look further back unasked, a few pages at most.
    private func loadMoreIfSparse() {
        guard headDone, autoPages < 5, (wantsMedia ? media.count < 12 : notes.count < 10) else { return }
        autoPages += 1
        loadOlder()
    }

    private func loadOlder() {
        guard headDone, !loadingOlder, !end.reached, let line, let book else { return }
        loadingOlder = true
        page += 1
        let (gen, thisPage) = (generation, page)
        queue.async { [weak self] in
            let (oldest, count) = (book.oldest, book.count)
            DispatchQueue.main.async {
                guard let self, self.generation == gen, self.page == thisPage else { return }
                guard let oldest, count < GroupsFeedRules.maxPosts else { self.loadingOlder = false; return }
                self.countBefore = count
                line.ask(Sub.older + String(thisPage), [GroupsFeedRules.older(than: oldest)])
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, self.generation == gen, self.page == thisPage, self.loadingOlder else { return }
            self.line?.done(Sub.older + String(thisPage))
            self.loadingOlder = false
        }
    }

    // MARK: - Who shows

    private func gate() -> GroupsFeedBook.Gate {
        let me = ConfigService.shared.activeAccountHexPubkey
        var trust = FeedService.shared.globalTrustSet()
        if !me.isEmpty { trust?.insert(me) }
        return .init(trust: trust, blocked: ConfigService.shared.activeAccountBlockedHexPubkeys, mutes: MuteListStore.shared.active)
    }

    /// Your web, the shield or your blocks changed: what is on hand is filtered again.
    func regate() {
        guard let book else { return }
        let gate = gate()
        queue.async { [weak self] in
            book.set(gate)
            self?.publish(book, raw: [])
        }
    }

    /// Someone was blocked while the feed is open: their posts go at once.
    func pruneBlocked() { regate() }

    // MARK: - Posts of yours, quoted posts

    /// A post sent only to `relays`, once one of them took it.
    func insertPosted(_ note: FeedNote, relays: [String]) {
        guard let book, address == relay, relays.contains(relay) else { return }
        queue.async { [weak self] in
            book.insert(note, json: nil)
            self?.publish(book, raw: [])
        }
    }

    /// A quoted post or a reply's parent, looked for on this relay only.
    func lookUp(_ id: String) {
        guard let line else { return }
        lookups.want(id) { line.ask($0, $1) }
    }

    /// Factory Reset.
    func forgetForReset() {
        close()
        for entry in kept { queue.sync { entry.book.forget() } }
        kept = []
        book = nil
        (address, relay, account) = ("", "", "")
        show(.init(), fresh: true)
    }
}

/// What the next draw takes. Used on the model's queue only.
private final class GroupsFeedPending: @unchecked Sendable {
    /// Set while a draw is on its way.
    var book: GroupsFeedBook?
    var raw: [(FeedNote, String)] = []
}
