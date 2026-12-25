import SwiftUI

/// The instant pass (SearchInstantLocal): on every keystroke, the profile
/// cache and the feed's notes are matched off the main thread and shown at
/// once; the streamed Global search then merges over them.
struct InstantSearchAnswer {
    let query: String
    let snapshot: GlobalSearchSnapshot
}

extension SearchView {
    /// Starts the instant pass for what is in the field now, dropping the one
    /// before it. A pasted note/profile link is left to `performSearch`.
    func runInstantSearch(_ query: String) {
        instantTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let matcher = SearchTermMatcher(query: trimmed), !Self.isNostrLink(trimmed) else {
            instantAnswer = nil
            return
        }
        // Copies on write: nothing is copied here on the main thread.
        let profiles = nostrService.profiles
        let notes = feedService.notes
        let accounts = configService.allAccountHexes
        let me = configService.activeAccountHexPubkey
        let follows = Set(feedService.followedPubkeys)
        let wot = feedService.webOfTrustForRanking
        let circle = peopleSearchCircle(own: me, follows: follows)
        let blocked = blockFilter.blocked
        instantTask = Task.detached(priority: .userInitiated) {
            let found = SearchInstantLocal.match(
                matcher: matcher, profiles: profiles, notes: notes,
                profileFields: { [$0.displayName, $0.name, $0.about, $0.nip05] },
                noteContent: \.content, noteTags: \.tags, createdAt: \.createdAt,
                maxNotes: .max,
                isCancelled: { Task.isCancelled })
            guard !Task.isCancelled else { return }
            var snapshot = GlobalSearchSnapshot()
            snapshot.notes = SearchOwnNotes.ranked(found.notes, accounts: accounts, follows: follows, wot: wot,
                                                   limit: SearchInstantLocal.maxNotes,
                                                   pubkey: \.pubkey, createdAt: \.createdAt, id: \.id)
            snapshot.vaultNoteIds = SearchOwnNotes.ids(found.notes, by: accounts, pubkey: \.pubkey, id: \.id)
            // Ranked and trimmed here, off the main thread: a short query can
            // match most of a large cache (about is matched too), and main
            // ranks this list again on every stream update (Tron #3390).
            // Found by name before found by bio, so the trim keeps names.
            let ranked = PeopleSearchRank.rank(found.profiles, query: trimmed, circle: circle,
                                               blocked: blocked, keepUnmatched: true,
                                               person: PeopleSearchRank.person)
            let people = PeopleSearchRank.byName(ranked, query: trimmed, person: PeopleSearchRank.person)
            snapshot.profiles = Array((people.named + people.others).prefix(SearchInstantLocal.maxProfiles))
            guard !Task.isCancelled else { return }
            let answer = InstantSearchAnswer(query: trimmed, snapshot: snapshot)
            await MainActor.run { applyInstant(answer) }
        }
    }

    @MainActor
    private func applyInstant(_ answer: InstantSearchAnswer) {
        guard searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == answer.query else { return }
        instantAnswer = answer
        let lowered = answer.query.lowercased()
        if liveQuery == answer.query, let live = globalSnapshot {
            // The stream for this query already answered: fold the instant
            // matches in instead of replacing what it found.
            let merged = mergedWithInstant(live, query: answer.query)
            globalSnapshot = merged
            searchResults = filteredResults(from: merged, query: lowered)
            return
        }
        // The stream has not started for this query yet (the 300 ms pause).
        // Whatever the last query's sources said no longer applies, but
        // their row stays where it is, all searching again; the who/when
        // filter re-applies to this answer until the stream's.
        globalSources = nostrService.plannedSearchSources(deviceRelay: feedService.localRelayURL)
        globalFinished = false
        globalSnapshot = answer.snapshot
        searchResults = filteredResults(from: answer.snapshot, query: lowered)
        isSearching = searchResults.isEmpty
    }

    /// The streamed answer with this query's instant matches added: stream
    /// first (newer kind 0s win), then the cache's extras; notes re-ranked.
    func mergedWithInstant(_ snapshot: GlobalSearchSnapshot, query: String) -> GlobalSearchSnapshot {
        guard let instant = instantAnswer, instant.query == query else { return snapshot }
        var merged = snapshot
        merged.vaultNoteIds.formUnion(instant.snapshot.vaultNoteIds)
        merged.profiles = SearchInstantLocal.union(snapshot.profiles, instant.snapshot.profiles, key: \.pubkey)
        let notes = SearchInstantLocal.union(snapshot.notes, instant.snapshot.notes, key: \.id)
        if notes.count != snapshot.notes.count {
            merged.notes = SearchOwnNotes.ranked(notes, accounts: configService.allAccountHexes,
                                                 follows: Set(feedService.followedPubkeys),
                                                 wot: feedService.webOfTrustForRanking,
                                                 limit: GlobalSearchSession.maxNotes,
                                                 pubkey: \.pubkey, createdAt: \.createdAt, id: \.id)
        }
        return merged
    }

    /// Same test `performSearch` uses to open a pasted reference.
    static func isNostrLink(_ text: String) -> Bool {
        guard let link = NostrURI(string: text) ?? NostrURI(pasted: text) else { return false }
        return QuoteReference.target(of: link) != nil
    }
}
