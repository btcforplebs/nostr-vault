import SwiftUI
import Combine

extension SearchView {
    func saveRecentSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        recentSearches.removeAll { $0.lowercased() == trimmed.lowercased() }
        recentSearches.insert(trimmed, at: 0)
        if recentSearches.count > 8 { recentSearches = Array(recentSearches.prefix(8)) }
        UserDefaults.standard.set(recentSearches, forKey: "recentSearches")
    }

    private func computeTrendingHashtags() -> [String] {
        var counts: [String: Int] = [:]
        for note in feedService.notes {
            for tag in note.tags where tag.count >= 2 && tag[0] == "t" {
                let hashtag = tag[1].lowercased()
                counts[hashtag, default: 0] += 1
            }
        }
        return counts.sorted { $0.value > $1.value }.prefix(8).map { $0.key }
    }

    /// Recomputes the empty state's trending hashtags into cached state. The feed streams events continuously, so these
    /// are throttled to avoid the empty state reshuffling on every published change.
    func refreshDiscovery(force: Bool = false) {
        guard searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastDiscoveryRefresh) >= 5 else { return }
        lastDiscoveryRefresh = now
        // Worked out after the frame on screen: on the tab's first open this
        // ran inside the appear pass, on top of building the whole tab.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1))
            guard searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            cachedTrending = computeTrendingHashtags()
        }
    }

    /// The active account's blocks, applied to everything a search returns.
    var blockFilter: SearchBlockFilter {
        SearchBlockFilter(blocked: configService.activeAccountBlockedHexPubkeys)
    }

    func visibleNotes(_ notes: [FeedNote], _ filter: SearchBlockFilter) -> [FeedNote] {
        let mutes = MuteListStore.shared.active
        return filter.notes(notes) { note, blocked in
            FeedFilterEngine.involvesBlocked(note, blocked: blocked,
                                             authorOf: { self.feedService.findNote(id: $0)?.pubkey })
        }.filter { !mutes.hides($0) }
    }

    /// Opens a note in the split pane's detail column when there is one, and
    /// falls back to the sheet everywhere else.
    func openNote(_ note: FeedNote) {
        if let noteDetailSelection {
            noteDetailSelection.select(note)
        } else {
            showingNoteDetail = note
        }
    }

    /// Runs the search for whatever is in the field right now, cancelling the debounce
    /// task so Return doesn't race a second search behind it.
    func searchNow() {
        searchDebounceTask?.cancel()
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        performSearch(query: searchQuery)
        saveRecentSearch(searchQuery)
    }

    func clearSearch() {
        searchDebounceTask?.cancel()
        searchQuery = ""
        resultTypeFilter = .all
        searchResults = .empty
        pendingDirectNoteId = nil
        isSearching = false
        globalSources = []
        globalSnapshot = nil
        globalFinished = true
        nostrService.cancelGlobalSearch()
        instantTask?.cancel()
        instantAnswer = nil
        liveQuery = ""
    }

    func performSearch(query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // A new query supersedes whatever Global search was streaming.
        nostrService.cancelGlobalSearch()
        globalSources = []
        globalSnapshot = nil
        globalFinished = true
        guard !trimmed.isEmpty else {
            searchResults = .empty
            pendingDirectNoteId = nil
            return
        }

        // A pasted note, article or profile reference opens it — `nostr:`
        // or bare, note1/nevent1/naddr1/npub1/nprofile1, or a shared profile
        // link (nostrvault.app/p/…). One that does not decode falls through
        // to an ordinary text search.
        if let link = NostrURI(string: trimmed) ?? NostrURI(pasted: trimmed),
           let target = QuoteReference.target(of: link) {
            switch target {
            case .note(let id), .address(let id):
                if let note = feedService.findNote(id: id) {
                    openNote(note)
                } else {
                    pendingDirectNoteId = id
                    isSearching = true
                    searchResults = .empty
                    // A pasted nevent's author and hint: the lookup asks their relays on a miss.
                    feedService.rememberNevent(trimmed)
                    feedService.fetchMissingNote(id: id, force: true)
                    endLookupIfMissing(feedService.unavailableNoteIds)
                }
            case .profile(let pubkey):
                var results = SearchResults()
                results.users[pubkey] = nostrService.profiles[pubkey] ?? FeedProfile(pubkey: pubkey)
                searchResults = results
                isSearching = false
                pendingDirectNoteId = nil
                #if os(iOS)
                // The profile covers the field: put the keyboard away with it.
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                #endif
                openPerson(pubkey)
            }
            return
        }

        pendingDirectNoteId = nil

        // Require at least 2 characters for general search
        let trimmedQuery = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard trimmedQuery.count >= 2 else {
            searchResults = .empty
            isSearching = false
            return
        }

        // Global search: this device's store, the Mac relay and the NIP-50
        // search relays at once, streamed as each answers.
        // The instant pass's matches stay on screen; the spinner is only for
        // a query nothing in memory matched.
        isSearching = searchResults.isEmpty || instantAnswer?.query != trimmed
        globalFinished = false
        globalSources = nostrService.plannedSearchSources(deviceRelay: feedService.localRelayURL)
        let requestedQuery = trimmed
        liveQuery = trimmed
        globalSearchLifetime.session = nostrService.startGlobalSearch(query: trimmed,
                                       deviceRelay: feedService.localRelayURL,
                                       follows: feedService.followedPubkeys) { snapshot in
            // Ignore stale updates (user changed query).
            guard self.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == requestedQuery else { return }
            // Instant matches from memory stay in while the sources answer.
            let merged = self.mergedWithInstant(snapshot, query: requestedQuery)
            // Sources report status every 150 ms; re-rank only when the
            // results themselves changed.
            let unchanged = self.globalSnapshot.map { Self.sameResults($0, merged) } ?? false
            self.globalSnapshot = merged
            if !unchanged {
                self.searchResults = self.filteredResults(from: merged, query: trimmedQuery)
            }
            self.openOutsideForTheOnlyExactMatch(query: requestedQuery)
            self.globalSources = snapshot.sources
            self.globalFinished = snapshot.isFinished
            self.isSearching = false
        }
    }

    /// Whether two streamed answers hold the same people and notes, so the
    /// ranking (PeopleSearchRank, ~10-20 ms for a thousand people) can be skipped.
    static func sameResults(_ a: GlobalSearchSnapshot, _ b: GlobalSearchSnapshot) -> Bool {
        a.profiles == b.profiles && a.notes.map(\.id) == b.notes.map(\.id)
    }

    /// Re-applies the who/when filter to the answer already on hand. Nothing
    /// is re-fetched: the stream keeps every match and the filter picks.
    func applySearchFilter() {
        guard let snapshot = globalSnapshot else { return }
        let trimmedQuery = searchQuery.lowercased().trimmingCharacters(in: .whitespaces)
        searchResults = filteredResults(from: snapshot, query: trimmedQuery)
    }

    /// Who is how close, for ranking people: "You" is every account on this
    /// device (search plan §1a, Logen 11-22), then follows, your web and the
    /// Haven's rank copy (hops 3+ and trust scores).
    func peopleSearchCircle(own: String, follows: Set<String>) -> PeopleSearchRank.Circle {
        PeopleSearchRank.Circle(own: configService.allAccountHexes.union([own]), follows: follows,
                                web: feedService.webOfTrustForRanking, copy: DiscoveryReachStore.shared.copy)
    }

    /// The fold opens by itself, once per query, when the only exact name
    /// match is outside your web (Logen 5d1ce4cb #1): they stay in the fold,
    /// but it is who you typed.
    func openOutsideForTheOnlyExactMatch(query: String) {
        guard !showsOutside, outsideAutoOpenedFor != query,
              PeopleSearchRank.outsideHoldsTheOnlyExactMatch(
                inside: searchResults.orderedUsers.map(\.value), outside: searchResults.outsideUsers,
                query: query, person: PeopleSearchRank.person) else { return }
        outsideAutoOpenedFor = query
        showsOutside = true
    }

    /// Your accounts' notes out, then blocks, then the who/when scope, then the per-type lists. Hashtags and
    /// links come from the notes that survived, so they follow the filter too.
    func filteredResults(from snapshot: GlobalSearchSnapshot, query trimmedQuery: String) -> SearchResults {
        let filter = blockFilter
        let scope = searchFilter
        let own = configService.activeAccountHexPubkey
        let follows = Set(feedService.followedPubkeys)
        let profiles = filter.profiles(snapshot.profiles, pubkey: \.pubkey)
            .filter { scope.allowsAuthor($0.pubkey, own: own, follows: follows) }
        let now = Date()
        // Your accounts' own notes live in Vault search, not here.
        let ownNotesGone = SearchOwnNotes.drop(snapshot.notes, accounts: configService.allAccountHexes, pubkey: \.pubkey)
        let notes = visibleNotes(ownNotesGone, filter)
            .filter { scope.allowsAuthor($0.pubkey, own: own, follows: follows) && scope.allowsDate($0.createdAt, now: now) }

        // People and notes from outside your web fold under one line; their
        // hashtags and links stay out with them (Logen 2026-11-13, option B).
        // People 3+ steps away (the Haven's rank copy) count as inside.
        let circle = peopleSearchCircle(own: own, follows: follows)
        let people = PeopleSearchRank.split(profiles, query: trimmedQuery, circle: circle,
                                            keepUnmatched: true, person: PeopleSearchRank.person)
        let found = GlobalSearchRanking.splitOutside(notes, own: [own], follows: follows, wot: circle.web,
                                                     distant: { circle.copy?[$0] != nil },
                                                     pubkey: \.pubkey)

        // Found by name on top; found only by bio below the notes.
        let inside = PeopleSearchRank.byName(people.inside, query: trimmedQuery, person: PeopleSearchRank.person)
        let outside = PeopleSearchRank.byName(people.outside, query: trimmedQuery, person: PeopleSearchRank.person)

        var results = SearchResults()
        for profile in inside.named {
            results.users[profile.pubkey] = profile
        }
        results.userOrder = inside.named.map(\.pubkey)
        results.bioUsers = inside.others
        results.outsideUsers = outside.named
        results.outsideBioUsers = outside.others
        // Already ranked own → follows → everyone, newest first in each.
        results.notes = Array(found.inside.prefix(100))
        results.outsideNotes = Array(found.outside.prefix(100))

        // The tag typed first, then the most used, then A-Z (HashtagSearchRank).
        // A typed "#" is not part of the tag.
        let tagQuery = trimmedQuery.replacingOccurrences(of: "#", with: "")
        let tagCounts = HashtagSearchRank.counts(found.inside) { note in
            extractHashtags(from: note.content).filter { !tagQuery.isEmpty && $0.contains(tagQuery) }
        }
        results.hashtags = HashtagSearchRank.order(tagCounts, query: trimmedQuery)

        results.links = extractURLs(from: results.notes)
        return results
    }

    private func extractHashtags(from text: String) -> [String] {
        let pattern = "#\\w+"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap {
            guard let range = Range($0.range, in: text) else { return nil }
            return String(text[range]).dropFirst().lowercased()
        }
    }

    /// Links found in the notes that matched. The list is keyed by URL in the
    /// UI, so the same URL is kept once — two notes sharing a link used to be
    /// two rows with the same SwiftUI identity.
    private func extractURLs(from notes: [FeedNote]) -> [SearchLink] {
        var links: [SearchLink] = []
        var seen = Set<String>()
        let urlPattern = "https?://[^\\s]+"

        guard let regex = try? NSRegularExpression(pattern: urlPattern) else { return [] }

        for note in notes {
            let matches = regex.matches(in: note.content, range: NSRange(note.content.startIndex..., in: note.content))
            for match in matches {
                guard let range = Range(match.range, in: note.content) else { continue }
                let url = String(note.content[range])
                guard seen.insert(url).inserted else { continue }
                links.append(SearchLink(url: url, title: url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: ""), noteId: note.id))
            }
        }

        return links
    }

    /// The pasted note isn't on any relay asked: say "No results" instead of
    /// looking for ever.
    func endLookupIfMissing(_ unavailable: Set<String>) {
        guard let id = pendingDirectNoteId, unavailable.contains(id) else { return }
        pendingDirectNoteId = nil
        isSearching = false
    }
}
