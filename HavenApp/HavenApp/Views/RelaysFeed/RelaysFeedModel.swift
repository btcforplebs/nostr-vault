import SwiftUI
import Combine

/// The Relays feed's posts: what the picked relays hold, newest first, and
/// nothing else (plan §2d). Its own sockets, one per picked relay, the way
/// the Hashtags feed runs: no outbox plan, no local relay or Vault merge, no
/// disk cache. The subscription stays open after EOSE for new posts; the end
/// of the list asks each relay for an older page.
///
/// Quoted notes and reply parents the rows ask for are looked up on the
/// same relays only (`lookUp`); one they don't have shows as not found.
/// Names, avatars and reaction counts still come the usual way.
///
/// Filtered by your Web of Trust, the same gate as Global
/// (`FeedService.globalTrustSet`, Logen 2026-12-08 Q2): with the shield on,
/// only people in your web (and you) show; switched to Everyone, all do.
/// Everything the relays sent is kept, so a change of web or shield
/// re-filters without asking again.
/// Android twin: ui/screens/feed/relays/RelaysFeedViewModel.kt.
@MainActor
final class RelaysFeedModel: ObservableObject {
    static let shared = RelaysFeedModel()

    /// What the feed shows: `received` that passes the trust gate.
    @Published private(set) var notes: [FeedNote] = []
    /// Every usable post the picked relays sent, newest first.
    private var received: [FeedNote] = []
    /// Who may show; nil is everyone.
    private var trust: Set<String>?
    @Published private(set) var isLoading = false
    @Published private(set) var loadingOlder = false
    /// Why a picked relay is quiet, for its picker row (§2d Feedback).
    @Published private(set) var status: [String: RelayReadStatus] = [:]

    /// The relays the posts on hand came from.
    private(set) var relays: [String] = []
    private var clients: [WebSocketClient] = []
    private var cancellables = Set<AnyCancellable>()
    private var pageClients: [WebSocketClient] = []
    private var pageCancellables = Set<AnyCancellable>()
    private var lookupClients: [WebSocketClient] = []
    private var lookupCancellables = Set<AnyCancellable>()
    private var seen = Set<String>()
    private var end = FeedPageEnd()
    /// People blocked since the sockets opened; their posts stay out.
    private var blocked = Set<String>()
    private var generation = 0
    private var page = 0
    /// Ids this feed marked "not found" in FeedService, handed back on stop
    /// so another feed may still look them up its own way.
    private var markedUnavailable = Set<String>()
    private var lookingUp = Set<String>()
    private let queue = DispatchQueue(label: "com.haven.relays-feed")

    nonisolated static let kinds = [1, 6, NIP88Poll.kind]
    static let firstPage = 100
    static let pageSize = 50
    static let maxNotes = 600

    private init() {}

    /// Reads `relays`. The same set again (back from a note) keeps the posts
    /// and only adds what is new.
    func start(relays: [String]) {
        let resuming = relays == self.relays && !received.isEmpty
        stop()
        generation += 1
        self.relays = relays
        trust = Self.currentTrust()
        blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
        if !resuming {
            notes = []
            received = []
            seen = []
            end = FeedPageEnd()
            status = [:]
        }
        guard !relays.isEmpty else { isLoading = false; return }
        isLoading = notes.isEmpty
        var filter: [String: Any] = ["kinds": Self.kinds, "limit": Self.firstPage]
        if resuming, let newest = received.first {
            filter["since"] = Int(FeedEventTime.seconds(newest.createdAt))
        }
        let gen = generation
        open(filter, prefix: "relays", live: true, into: &clients, store: { [unowned self] in $0.store(in: &self.cancellables) },
             onNote: { [weak self] note in
                 guard let self, self.generation == gen else { return }
                 self.insert(note)
             },
             onEnd: { [weak self] relay, result in
                 guard let self, self.generation == gen else { return }
                 self.status[relay] = result
                 if self.status.count >= self.relays.count || result == .ok { self.isLoading = false }
                 if result == .ok { self.loadMoreIfSparse() }
             })
        // Never spin forever if every relay is slow or down.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.generation == gen else { return }
            self.isLoading = false
            for relay in self.relays where self.status[relay] == nil { self.status[relay] = .noAnswer }
        }
    }

    /// Your web or the shield changed: filter again what is on hand.
    func trustChanged() {
        let next = Self.currentTrust()
        guard next != trust else { return }
        trust = next
        notes = received.filter(passes)
        loadMoreIfSparse()
    }

    /// Someone was blocked while the feed is open: their posts go at once.
    func pruneBlocked() {
        blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
        guard received.contains(where: isBlocked) else { return }
        received.removeAll(where: isBlocked)
        notes.removeAll(where: isBlocked)
    }

    private func isBlocked(_ note: FeedNote) -> Bool {
        blocked.contains(note.pubkey) || (note.repostedBy.map(blocked.contains) ?? false)
    }

    /// Pull to refresh: open lines afresh and look for older posts again,
    /// keeping what is on screen.
    func reload() {
        end = FeedPageEnd()
        start(relays: relays)
    }

    /// Your web hid nearly everything on a busy relay: look further back
    /// instead of saying there is nothing.
    private func loadMoreIfSparse() {
        guard FeedPageEnd.needsMore(shown: notes.count, received: received.count, screened: trust != nil,
                                    limit: Self.maxNotes) else { return }
        loadOlder()
    }

    private static func currentTrust() -> Set<String>? {
        guard var web = FeedService.shared.globalTrustSet() else { return nil }
        let me = ConfigService.shared.activeAccountHexPubkey
        if !me.isEmpty { web.insert(me) }
        return web
    }

    /// A repost shows when the person who reposted it is trusted.
    private func passes(_ note: FeedNote) -> Bool {
        guard let trust else { return true }
        return trust.contains(note.repostedBy ?? note.pubkey)
    }

    func refresh() {
        let current = relays
        relays = []
        start(relays: current)
    }

    func stop() {
        clients.forEach { $0.disconnect() }
        clients = []
        cancellables.removeAll()
        stopPage()
        lookupClients.forEach { $0.disconnect() }
        lookupClients = []
        lookupCancellables.removeAll()
        lookingUp = []
        let feed = FeedService.shared
        for id in markedUnavailable { feed.unavailableNoteIds.remove(id) }
        markedUnavailable = []
    }

    private func stopPage() {
        pageClients.forEach { $0.disconnect() }
        pageClients = []
        pageCancellables.removeAll()
        loadingOlder = false
    }

    /// Call as each row shows: near the end, the next older page.
    func rowAppeared(_ note: FeedNote) {
        guard let index = notes.lastIndex(where: { $0.id == note.id }), index >= notes.count - 5 else { return }
        loadOlder()
    }

    private func loadOlder() {
        guard !loadingOlder, !end.reached, let oldest = received.last, !relays.isEmpty else { return }
        let filter: [String: Any] = ["kinds": Self.kinds, "limit": Self.pageSize,
                                     "until": Int(FeedEventTime.before(FeedEventTime.seconds(oldest.createdAt)))]
        let gen = generation
        page += 1
        let thisPage = page
        loadingOlder = true
        var added = 0
        var ended = 0
        var answered = 0
        let asked = relays.count
        let finish: () -> Void = { [weak self] in
            guard let self, self.generation == gen, self.page == thisPage, self.loadingOlder else { return }
            self.end.pageDone(added: added, answered: answered, asked: asked)
            self.stopPage()
            if answered > 0 { self.loadMoreIfSparse() }
        }
        open(filter, prefix: "relays-older", into: &pageClients, store: { [unowned self] in $0.store(in: &self.pageCancellables) },
             onNote: { [weak self] note in
                 guard let self, self.generation == gen, self.page == thisPage else { return }
                 if self.insert(note) { added += 1 }
             },
             onEnd: { [weak self] _, result in
                 guard let self, self.generation == gen, self.page == thisPage else { return }
                 ended += 1
                 if result != .failed { answered += 1 }
                 if ended >= asked { finish() }
             })
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { finish() }
    }

    /// A post this feed published, once a picked relay said OK (§2e Result).
    func insertPosted(_ note: FeedNote) {
        insert(note)
    }

    // MARK: Referenced notes

    /// A quote or reply parent a row asks for, looked up on the picked relays
    /// only. Not there: the row's "not found" placeholder.
    func lookUp(_ id: String) {
        let feed = FeedService.shared
        guard feed.findNote(id: id) == nil, !lookingUp.contains(id), !relays.isEmpty else { return }
        var filter: [String: Any]
        if id.hasPrefix(QuoteReference.coordinatePrefix) {
            guard let (kind, pubkey, dTag) = QuoteReference.parseCoordinate(id) else { return }
            filter = ["kinds": [kind], "authors": [pubkey], "#d": [dTag], "limit": 1]
        } else {
            guard QuoteReference.isEventId(id) else { return }
            filter = ["ids": [id], "limit": 1]
        }
        lookingUp.insert(id)
        let gen = generation
        let wanted = id
        var found = false
        var answered = 0
        let giveUp: () -> Void = { [weak self] in
            guard let self, self.generation == gen, !found, self.lookingUp.contains(wanted) else { return }
            self.lookingUp.remove(wanted)
            if feed.findNote(id: wanted) == nil {
                feed.fetchingNoteIds.remove(wanted)
                feed.unavailableNoteIds.insert(wanted)
                self.markedUnavailable.insert(wanted)
            }
        }
        openRaw(filter, prefix: "relays-ref", into: &lookupClients,
                store: { [unowned self] in $0.store(in: &self.lookupCancellables) },
                onEvent: { [weak self] ev in
                    guard let self, self.generation == gen, !found else { return }
                    let evId = ev["id"] as? String ?? ""
                    let matches = evId == wanted || (wanted.hasPrefix(QuoteReference.coordinatePrefix)
                        && QuoteReference.matcher(for: wanted).matches(id: evId, kind: ev["kind"] as? Int ?? -1,
                                                                        pubkey: ev["pubkey"] as? String ?? "",
                                                                        tags: ev["tags"] as? [[String]] ?? []))
                    guard matches else { return }
                    found = true
                    self.lookingUp.remove(wanted)
                    // handleParentNoteFetch takes only what was asked for.
                    feed.fetchingNoteIds.insert(wanted)
                    feed.handleParentNoteFetch(ev)
                },
                onEnd: { [weak self] _, _ in
                    guard let self else { return }
                    answered += 1
                    if answered >= self.relays.count { giveUp() }
                })
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { giveUp() }
    }

    // MARK: Sockets

    /// One socket per picked relay, one REQ each. `onEnd` runs once per relay:
    /// EOSE, CLOSED, or a failed connect.
    private func open(_ filter: [String: Any], prefix: String, live: Bool = false, into list: inout [WebSocketClient],
                      store: (AnyCancellable) -> Void,
                      onNote: @escaping (FeedNote) -> Void,
                      onEnd: @escaping (String, RelayReadStatus) -> Void) {
        let blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
        let mutes = MuteListStore.shared.active
        openRaw(filter, prefix: prefix, live: live, into: &list, store: store, parse: { ev in
            Self.note(from: ev, blocked: blocked, mutes: mutes)
        }, onItem: { (pair: (FeedNote, String)) in
            FeedService.shared.cacheRawEvent(id: pair.0.id, json: pair.1)
            onNote(pair.0)
        }, onEnd: onEnd)
    }

    private func openRaw(_ filter: [String: Any], prefix: String, into list: inout [WebSocketClient],
                         store: (AnyCancellable) -> Void,
                         onEvent: @escaping ([String: Any]) -> Void,
                         onEnd: @escaping (String, RelayReadStatus) -> Void) {
        openRaw(filter, prefix: prefix, into: &list, store: store, parse: { ev in
            NostrEventVerifier.isValid(ev) ? ev : nil
        }, onItem: onEvent, onEnd: onEnd)
    }

    /// `live` keeps each line: it asks again on every open and dials again after
    /// a drop, and `onEnd` then reports each answer, not only the first.
    private func openRaw<Item>(_ filter: [String: Any], prefix: String, live: Bool = false, into list: inout [WebSocketClient],
                               store: (AnyCancellable) -> Void,
                               parse: @escaping ([String: Any]) -> Item?,
                               onItem: @escaping (Item) -> Void,
                               onEnd: @escaping (String, RelayReadStatus) -> Void) {
        let subId = "\(prefix)-\(UUID().uuidString.prefix(8))"
        guard let data = try? JSONSerialization.data(withJSONObject: ["REQ", subId, filter] as [Any]),
              let req = String(data: data, encoding: .utf8) else { return }
        for relay in relays {
            guard let url = URL(string: relay) else { onEnd(relay, .failed); continue }
            let client = WebSocketClient()
            client.isTemporary = true
            // NIP-42 where the relay is one of the account's own (RelayAuthResponder).
            client.answerRelayAuth()
            list.append(client)
            var sent = false
            var ended = false
            let end: (RelayReadStatus) -> Void = { result in
                guard live || !ended else { return }
                ended = true
                onEnd(relay, result)
            }
            store(client.$connectionState
                .receive(on: DispatchQueue.main)
                .sink { [weak client] state in
                    guard let client else { return }
                    if state == .connected, !sent, !live {
                        sent = true
                        client.send(text: req)
                    } else if state == .error {
                        end(.failed)
                    }
                })
            store(client.messageSubject
                .receive(on: queue)
                .compactMap { message -> RelaysFeedFrame<Item>? in
                    guard let frame = RelaysFeedRawFrame.read(message, subId: subId) else { return nil }
                    switch frame {
                    case .event(let ev): return parse(ev).map { .item($0) }
                    case .eose: return .eose
                    case .closed(let reason): return .closed(reason)
                    }
                }
                .receive(on: DispatchQueue.main)
                .sink { [weak client] frame in
                    switch frame {
                    case .item(let item): onItem(item)
                    case .eose: end(.ok)
                    case .closed(let reason):
                        // Refused until we sign in, and signing is under way: wait.
                        if let client, client.closedAwaitsSignIn("CLOSED", subId) { return }
                        end(RelayReadStatus.closed(reason: reason))
                    }
                })
            guard live else { client.connect(url: url); continue }
            let gen = generation
            store(client.keepOpen(url, wanted: { [weak self, weak client] in
                guard let self, self.generation == gen else { return false }
                return self.clients.contains { $0 === client }
            }, ask: { $0.send(text: req) }))
        }
    }

    /// Keeps a post; true when it was new (for paging). Shown when it passes.
    @discardableResult
    private func insert(_ note: FeedNote) -> Bool {
        guard !isBlocked(note), seen.insert(note.id).inserted else { return false }
        Self.insert(note, into: &received)
        if passes(note) { Self.insert(note, into: &notes) }
        return true
    }

    private static func insert(_ note: FeedNote, into list: inout [FeedNote]) {
        let index = list.firstIndex { $0.createdAt < note.createdAt } ?? list.endIndex
        list.insert(note, at: index)
        if list.count > maxNotes { list.removeLast(list.count - maxNotes) }
    }

    /// A usable post and its raw JSON (for reposting it), or nil. Runs off
    /// the main thread: every signature is checked, since a relay can send
    /// anything under any author.
    nonisolated static func note(from ev: [String: Any], blocked: Set<String>, mutes: MuteList, kinds: [Int] = RelaysFeedModel.kinds) -> (FeedNote, String)? {
        guard let id = ev["id"] as? String,
              let pubkey = ev["pubkey"] as? String,
              let content = ev["content"] as? String,
              let createdAt = ev["created_at"] as? Int64, FeedEventTime.isSane(createdAt),
              let kind = ev["kind"] as? Int, kinds.contains(kind),
              let tags = ev["tags"] as? [[String]],
              !blocked.contains(pubkey),
              NostrEventVerifier.isValid(ev) else { return nil }
        // A bare repost points at a post these relays may not have; only one
        // carrying its post is shown.
        if kind == 6 && content.isEmpty { return nil }
        let note = FeedNote(id: id, pubkey: pubkey, content: content,
                            createdAt: Date(timeIntervalSince1970: TimeInterval(createdAt)),
                            tags: tags, kind: kind, repostedBy: kind == 6 ? pubkey : nil)
        if kind == 6 && note.pubkey == pubkey { return nil }   // embedded post didn't verify
        if blocked.contains(note.pubkey) || mutes.hides(note) { return nil }
        if FeedNote.isFeedNoise(kind: note.kind, content: note.content, tags: note.tags) { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: ev),
              let json = String(data: data, encoding: .utf8) else { return nil }
        return (note, json)
    }
}

/// Why a picked relay is (or isn't) giving the feed posts.
enum RelayReadStatus: Equatable {
    case ok
    case failed
    case noAnswer
    case needsSignIn
    case refused

    static func closed(reason: String) -> RelayReadStatus {
        let r = reason.lowercased()
        return AuthRequired.asks(reason) || r.hasPrefix("restricted") ? .needsSignIn : .refused
    }

    /// The picker row's note, or nil when all is well.
    var label: String? {
        switch self {
        case .ok: return nil
        case .failed: return "Couldn't connect"
        case .noAnswer: return "No answer"
        case .needsSignIn: return "Needs sign-in"
        case .refused: return "Refused"
        }
    }
}

/// One relay frame for a subscription, parsed.
private enum RelaysFeedFrame<Item> {
    case item(Item)
    case eose
    case closed(String)
}

private enum RelaysFeedRawFrame {
    case event([String: Any])
    case eose
    case closed(String)
}

private extension RelaysFeedRawFrame {
    static func read(_ message: String, subId: String) -> RelaysFeedRawFrame? {
        guard let data = message.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let type = array.first as? String, array.count >= 2,
              (array[1] as? String) == subId else { return nil }
        switch type {
        case "EVENT": return (array.count >= 3 ? array[2] as? [String: Any] : nil).map { .event($0) }
        case "EOSE": return .eose
        case "CLOSED": return .closed(array.count >= 3 ? (array[2] as? String ?? "") : "")
        default: return nil
        }
    }
}
