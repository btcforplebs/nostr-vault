import Combine
import SwiftUI

/// Runs the Vault's search against the local relay — the same
/// `localRelaySearch` the Search tab's Relay mode used, widened to the kinds
/// the Vault holds — and turns its matches into the result sections.
@MainActor
final class VaultSearchModel: ObservableObject {
    struct Results {
        var people: [FeedProfile] = []
        var notes: [FeedNote] = [] {
            didSet { notesBySection = VaultSearchLogic.bySection(notes, kind: \.kind) }
        }
        /// `notes` by section, kept with them (V-A11).
        private(set) var notesBySection: [VaultSearchLogic.Section: [FeedNote]] = [:]
        var hashtags: [String] = []
        var links: [VaultSearchLogic.Link] = []
        /// Whose each note is, by note id: its writer's, and the accounts
        /// that reposted, liked or bookmarked it.
        var accounts: [String: [String]] = [:]

        func count(_ section: VaultSearchLogic.Section) -> Int {
            switch section {
            case .people: return people.count
            case .notes, .articles, .media: return notes(in: section).count
            case .hashtags: return hashtags.count
            case .links: return links.count
            }
        }

        func notes(in section: VaultSearchLogic.Section) -> [FeedNote] {
            notesBySection[section] ?? []
        }

        var isEmpty: Bool { people.isEmpty && notes.isEmpty && hashtags.isEmpty && links.isEmpty }
    }

    /// Whose stuff a search covers (Logen 2026-12-25: every account signed in
    /// on this device; 2026-12-02: only what they wrote, reposted, liked or
    /// bookmarked).
    struct Scope {
        /// Lowercased hex, in switcher order.
        var accounts: [String]
        /// The account in use.
        var active: String
        /// Who each account blocks.
        var blocked: [String: Set<String>]
    }

    typealias Status = VaultSearchLogic.Status

    /// Notes, articles, highlights, comments, polls and media. Reposts are
    /// left out: their content is the reposted event's JSON.
    static let noteKinds: [Int] = NostrService.relayTabNoteKinds.filter { $0 != 6 }
        + VaultSearchLogic.mediaKinds.sorted()

    @Published private(set) var results = Results()
    @Published private(set) var state = VaultSearchLogic.QueryState()

    var status: Status { state.status }
    /// Your own posts are shown and the rest is still being read.
    var isReadingTheRest: Bool { state.isReadingTheRest }
    /// Relays are being asked for old notes this device no longer holds.
    @Published private(set) var isFetchingOlder = false
    /// The query the results are for.
    var resultsQuery: String { state.resultsQuery }

    private var pending: Task<Void, Never>?
    private let loader = VaultOwnStuffLoader.shared
    private var watching = Set<AnyCancellable>()

    /// The answer on screen, kept so older notes can be added under it.
    private struct Landing {
        let query: String
        let status: Status
        /// Matching notes, in the groups they are shown in.
        var groups: [[FeedNote]]
        /// How many of the loader's `older` batches are in `groups`.
        var olderSeen = 0
        let scope: Scope
        let feedService: FeedService
    }
    private var landing: Landing?
    /// More than one account is searched, so each note says whose it is.
    var coversSeveralAccounts: Bool { (landing?.scope.accounts.count ?? 0) > 1 }

    init() {
        // Both are told before the loader's own value changes.
        loader.$isFetchingOlder.receive(on: RunLoop.main).sink { [weak self] now in
            if self?.isFetchingOlder != now { self?.isFetchingOlder = now }
        }.store(in: &watching)
        loader.$older.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.addOlder()
        }.store(in: &watching)
    }

    /// Searches `query` after a short pause, so typing does not start a walk
    /// of the whole store per keystroke. `now` skips the pause (Return).
    func search(_ query: String, now: Bool = false,
                nostrService: NostrService, feedService: FeedService, scope: Scope) {
        pending?.cancel()
        pending = nil
        switch state.typed(query) {
        case .clear:
            nostrService.cancelLocalRelaySearch()
            clearResults()
        case .keep:
            // Whatever is still walking is for a query the field has left.
            nostrService.cancelLocalRelaySearch()
        case .run(let trimmed):
            pending = Task { [weak self] in
                if !now { try? await Task.sleep(for: .milliseconds(300)) }
                guard !Task.isCancelled, let self else { return }
                self.run(trimmed, scope: scope, nostrService: nostrService, feedService: feedService)
            }
        }
    }

    func cancel(nostrService: NostrService) {
        pending?.cancel()
        pending = nil
        nostrService.cancelLocalRelaySearch()
        clearResults()
        state.reset()
    }

    private func clearResults() {
        results = Results()
        landing = nil
    }

    private func run(_ query: String, scope: Scope, nostrService: NostrService, feedService: FeedService) {
        guard state.started(query) else { return }
        func land(_ mine: [FeedNote], _ rest: [FeedNote], as status: Status) {
            self.land(query, mine: mine, rest: rest, as: status, scope: scope, feedService: feedService)
        }
        let accounts = scope.accounts
        if accounts.isEmpty {
            // No account: nothing is yours. An empty `authors` must not reach
            // the relay, where it may read as no filter.
            nostrService.cancelLocalRelaySearch()
            land([], [], as: .done)
            return
        }
        let relayURL = feedService.localRelayURL
        // What you reposted, liked or bookmarked, read beside the walk.
        let extra = Task { @MainActor [loader] in
            await loader.notes(accounts: accounts, relayURL: relayURL).notes
        }
        guard let relayURL else {
            // The relay is still starting: search what the app has loaded
            // rather than show nothing.
            runInMemory(query, accounts: accounts, extra: extra,
                        nostrService: nostrService, feedService: feedService) { land($0, $1, as: $2) }
            return
        }
        nostrService.localRelaySearch(query: query, relayURL: relayURL,
                                      noteKinds: Self.noteKinds, allTerms: true,
                                      authors: accounts) { [loader] found in
            Task { @MainActor in
                // Your own posts show now: likes, reposts and bookmarks can
                // take seconds the first time (search audit 4).
                if !loader.isReady(accounts: accounts) { land(found.notes, [], as: .searching) }
                let more = await extra.value
                land(found.notes, more, as: found.isCutShort ? .cutShort : .done)
            }
        }
    }

    /// The relay-down fallback: the same matching over the Vault events and
    /// feed notes already in memory.
    private func runInMemory(_ query: String, accounts: [String], extra: Task<[FeedNote], Never>,
                             nostrService: NostrService, feedService: FeedService,
                             land: @escaping @MainActor ([FeedNote], [FeedNote], Status) -> Void) {
        let kinds = Set(Self.noteKinds)
        let events = nostrService.events
        let feedNotes = feedService.notes
        let matcher = LocalSearchMatcher(allTermsOf: query)
        let mine = Set(accounts)
        Task { [loader] in
            let notes = await Task.detached(priority: .userInitiated) { () -> [FeedNote] in
                func isMine(_ kind: Int, _ pubkey: String) -> Bool {
                    kinds.contains(kind) && mine.contains(pubkey.lowercased())
                }
                var notes = events.filter { isMine($0.kind, $0.pubkey) }.map {
                    FeedNote(id: $0.id, pubkey: $0.pubkey, content: $0.content,
                             createdAt: $0.createdAtDate, tags: $0.tags, kind: $0.kind)
                }
                notes += feedNotes.filter { isMine($0.kind, $0.pubkey) }
                return notes.filter { matcher?.matchesNote(content: $0.content, tags: $0.tags) ?? false }
            }.value
            if !loader.isReady(accounts: accounts) { land(notes, [], .searching) }
            let more = await extra.value
            land(notes, more, .inMemory)
        }
    }

    /// Your notes (`mine`, already matched), then the reposted, liked and
    /// bookmarked ones that match, then any older ones relays already sent.
    /// `.searching`: only the first part is here.
    /// Never inlined: with this inside `run`, a release build crashes the Swift
    /// 6.4 optimiser (SimplifyCFG).
    @inline(never)
    private func land(_ query: String, mine: [FeedNote], rest: [FeedNote], as status: Status, scope: Scope,
                      feedService: FeedService) {
        guard status == .searching ? state.landedOwn(query) : state.landed(query, as: status) else { return }
        let accounts = Set(scope.accounts)
        landing = Landing(query: query, status: status,
                          groups: [mine.filter { accounts.contains($0.pubkey.lowercased()) }, matching(rest, query)],
                          scope: scope, feedService: feedService)
        if status == .searching { show() } else { addOlder(evenIfNone: true) }
    }

    private func matching(_ notes: [FeedNote], _ query: String) -> [FeedNote] {
        guard let matcher = LocalSearchMatcher(allTermsOf: query) else { return [] }
        let kinds = Set(Self.noteKinds)
        return notes.filter { kinds.contains($0.kind) && matcher.matchesNote(content: $0.content, tags: $0.tags) }
    }

    /// Puts the batches relays sent since under what is on screen.
    private func addOlder(evenIfNone: Bool = false) {
        guard var landing, landing.status != .searching, landing.query == state.live else { return }
        // The accounts changed: the loader started over.
        if landing.olderSeen > loader.older.count { landing.olderSeen = 0 }
        let new = loader.older.dropFirst(landing.olderSeen).map { matching($0, landing.query) }.filter { !$0.isEmpty }
        landing.olderSeen = loader.older.count
        landing.groups += new
        self.landing = landing
        if evenIfNone || !new.isEmpty { show() }
    }

    private func show() {
        guard let landing else { return }
        let scope = landing.scope
        let hidden = scope.blocked.mapValues { SearchBlockFilter(blocked: $0) }
        var accounts: [String: [String]] = [:]
        let notes = VaultSearchLogic.inGroups(landing.groups, id: \.id, createdAt: \.createdAt).filter { note in
            let whose = VaultOwnStuff.accounts(author: note.pubkey, givers: loader.givers[note.id] ?? [],
                                               among: scope.accounts)
            let isHidden = VaultOwnStuff.isHidden(accounts: whose, active: scope.active) { account in
                hidden[account]?.notes([note]) { note, blocked in
                    FeedFilterEngine.involvesBlocked(note, blocked: blocked,
                                                     authorOf: { landing.feedService.findNote(id: $0)?.pubkey })
                }.isEmpty ?? false
            }
            if !isHidden { accounts[note.id] = whose }
            return !isHidden
        }
        var results = Results()
        results.notes = notes
        results.accounts = accounts
        results.hashtags = VaultSearchLogic.hashtags(contents: notes.map { ($0.content, $0.tags) }, query: landing.query)
        results.links = VaultSearchLogic.links(notes: notes.map { ($0.id, $0.content) })
        self.results = results
    }
}
