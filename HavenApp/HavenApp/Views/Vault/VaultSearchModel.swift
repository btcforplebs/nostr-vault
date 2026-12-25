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
    /// The query the results are for.
    var resultsQuery: String { state.resultsQuery }

    private var pending: Task<Void, Never>?

    /// Searches `query` after a short pause, so typing does not start a walk
    /// of the whole store per keystroke. `now` skips the pause (Return).
    /// `me`: the account in use, whose stuff this searches (Logen
    /// 2026-12-02: your posts, replies, reposts, likes and bookmarks only).
    func search(_ query: String, now: Bool = false,
                nostrService: NostrService, feedService: FeedService, blocked: Set<String>, me: String) {
        pending?.cancel()
        pending = nil
        switch state.typed(query) {
        case .clear:
            nostrService.cancelLocalRelaySearch()
            results = Results()
        case .keep:
            // Whatever is still walking is for a query the field has left.
            nostrService.cancelLocalRelaySearch()
        case .run(let trimmed):
            pending = Task { [weak self] in
                if !now { try? await Task.sleep(for: .milliseconds(300)) }
                guard !Task.isCancelled, let self else { return }
                self.run(trimmed, me: me,
                         nostrService: nostrService, feedService: feedService, blocked: blocked)
            }
        }
    }

    func cancel(nostrService: NostrService) {
        pending?.cancel()
        pending = nil
        nostrService.cancelLocalRelaySearch()
        results = Results()
        state.reset()
    }

    private func run(_ query: String, me: String,
                     nostrService: NostrService, feedService: FeedService, blocked: Set<String>) {
        guard state.started(query) else { return }
        let me = me.lowercased()
        if me.isEmpty {
            // No account: nothing is yours. An empty `authors` must not reach
            // the relay, where it may read as no filter.
            nostrService.cancelLocalRelaySearch()
            land(query, me: me, notes: [], extra: [], as: .done,
                 nostrService: nostrService, feedService: feedService, blocked: blocked)
            return
        }
        let relayURL = feedService.localRelayURL
        // What you reposted, liked or bookmarked, read beside the walk.
        let extra = Task { @MainActor in
            await VaultOwnStuffLoader.shared.notes(me: me, relayURL: relayURL, kinds: Set(Self.noteKinds))
        }
        guard let relayURL else {
            // The relay is still starting: search what the app has loaded
            // rather than show nothing.
            runInMemory(query, me: me, extra: extra, nostrService: nostrService, feedService: feedService, blocked: blocked)
            return
        }
        nostrService.localRelaySearch(query: query, relayURL: relayURL,
                                      noteKinds: Self.noteKinds, allTerms: true,
                                      authors: [me]) { [weak self] found in
            Task { @MainActor in
                // Your own posts show now: likes, reposts and bookmarks can
                // take seconds the first time (search audit 4).
                if !VaultOwnStuffLoader.shared.isReady(me: me) {
                    self?.land(query, me: me, notes: found.notes, extra: [], as: .searching,
                               nostrService: nostrService, feedService: feedService, blocked: blocked)
                }
                let more = await extra.value
                self?.land(query, me: me, notes: found.notes, extra: more,
                           as: found.isCutShort ? .cutShort : .done,
                           nostrService: nostrService, feedService: feedService, blocked: blocked)
            }
        }
    }

    /// The relay-down fallback: the same matching over the profiles, Vault
    /// events and feed notes already in memory.
    private func runInMemory(_ query: String, me: String, extra: Task<[FeedNote], Never>,
                             nostrService: NostrService, feedService: FeedService, blocked: Set<String>) {
        let kinds = Set(Self.noteKinds)
        let events = nostrService.events
        let feedNotes = feedService.notes
        Task { [weak self] in
            let notes = await Task.detached(priority: .userInitiated) { () -> [FeedNote] in
                var seen = Set<String>()
                var notes: [FeedNote] = []
                for event in events where kinds.contains(event.kind) && event.pubkey.lowercased() == me
                    && seen.insert(event.id).inserted {
                    notes.append(FeedNote(id: event.id, pubkey: event.pubkey, content: event.content,
                                          createdAt: event.createdAtDate, tags: event.tags, kind: event.kind))
                }
                for note in feedNotes where kinds.contains(note.kind) && note.pubkey.lowercased() == me
                    && seen.insert(note.id).inserted {
                    notes.append(note)
                }
                return notes
            }.value
            if !VaultOwnStuffLoader.shared.isReady(me: me) {
                self?.land(query, me: me, notes: notes, extra: [], as: .searching, checked: false,
                           nostrService: nostrService, feedService: feedService, blocked: blocked)
            }
            let more = await extra.value
            self?.land(query, me: me, notes: notes, extra: more, as: .inMemory, checked: false,
                       nostrService: nostrService, feedService: feedService, blocked: blocked)
        }
    }

    /// Your notes that match, then the reposted, liked and bookmarked ones
    /// that match, each once. `.searching`: the second part is still to come.
    /// `checked`: the relay walk already matched `mine`.
    private func land(_ query: String, me: String, notes mine: [FeedNote], extra: [FeedNote], as result: Status,
                      checked: Bool = true, nostrService: NostrService, feedService: FeedService, blocked: Set<String>) {
        guard result == .searching ? state.landedOwn(query) : state.landed(query, as: result) else { return }
        let matcher = LocalSearchMatcher(allTermsOf: query)
        func matches(_ note: FeedNote) -> Bool {
            matcher?.matchesNote(content: note.content, tags: note.tags) ?? false
        }
        let found = VaultSearchLogic.ownFirst(
            mine.filter { $0.pubkey.lowercased() == me && (checked || matches($0)) },
            then: extra.filter(matches), id: \.id, createdAt: \.createdAt)
        let filter = SearchBlockFilter(blocked: blocked)
        let notes = filter.notes(found) { note, blocked in
            FeedFilterEngine.involvesBlocked(note, blocked: blocked,
                                             authorOf: { feedService.findNote(id: $0)?.pubkey })
        }
        var results = Results()
        results.notes = notes
        results.hashtags = VaultSearchLogic.hashtags(contents: notes.map { ($0.content, $0.tags) }, query: query)
        results.links = VaultSearchLogic.links(notes: notes.map { ($0.id, $0.content) })
        self.results = results
    }
}
