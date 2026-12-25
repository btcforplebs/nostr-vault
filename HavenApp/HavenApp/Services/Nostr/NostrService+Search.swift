import Foundation
import Combine
import SwiftUI

extension NostrService {
    /// Global search: this device's store, the Mac relay (iOS, when set) and
    /// every configured NIP-50 search relay, all at once. `onUpdate` runs on
    /// the main queue each time a source answers — results stream in, ranked
    /// own posts → follows → everyone — and a last time with `isFinished`.
    /// Any prior Global search is cancelled first.
    ///
    /// - Parameter deviceRelay: the embedded relay's URL, or nil if it is not
    ///   running. On macOS this IS the Mac relay, so the Mac is not asked twice.
    /// - Returns: the running session (nil for a query too short to run), so
    ///   the caller can stop it when it goes away.
    @discardableResult
    func startGlobalSearch(query: String,
                           deviceRelay: URL?,
                           follows: [String],
                           onUpdate: @escaping (GlobalSearchSnapshot) -> Void) -> GlobalSearchSession? {
        cancelGlobalSearch()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            var done = GlobalSearchSnapshot()
            done.isFinished = true
            onUpdate(done)
            return nil
        }

        var request = GlobalSearchSession.Request(
            query: trimmed,
            searchRelays: SearchRelaySettings.relays.compactMap { URL(string: $0) },
            deviceRelay: deviceRelay)
        request.macRelay = searchMacRelay(deviceRelay: deviceRelay)
        request.cachedProfiles = profiles
        request.own = Set([activeHexPubkey, ownerHexPubkey].filter { !$0.isEmpty })
        request.ownNoteAuthors = ConfigService.shared.allAccountHexes
        request.vaultAccount = ConfigService.shared.activeAccountHexPubkey
        request.follows = Set(follows)
        request.wot = FeedService.shared.webOfTrustForRanking

        let session = GlobalSearchSession(request: request) { [weak self] snapshot in
            guard let self = self else { return }
            // Merge discovered profiles into the shared cache so avatars/names render.
            self.addMissingProfiles(snapshot.profiles)
            onUpdate(snapshot)
        }
        globalSearchSession = session
        session.start()
        return session
    }

    /// The Mac relay Global search asks beside this device's store.
    /// `macRelayURL(config:)` is "" on macOS: there it is the device relay.
    private func searchMacRelay(deviceRelay: URL?) -> URL? {
        let mac = RelayConfiguration.macRelayURL(config: ConfigService.shared.config)
        guard !mac.isEmpty, let url = URL(string: mac), url.host != deviceRelay?.host else { return nil }
        return url
    }

    /// The sources the next Global search will ask, all still searching.
    func plannedSearchSources(deviceRelay: URL?) -> [GlobalSearchSourceStatus] {
        GlobalSearchSession.plannedSources(searchRelays: SearchRelaySettings.relays.compactMap { URL(string: $0) },
                                           macRelay: searchMacRelay(deviceRelay: deviceRelay))
    }

    /// NIP-50 lookup against the search relays only. Used by @-mention lookup:
    /// discovered profiles are merged into `profiles`, and `completion` runs on
    /// the main queue each time a relay answers (so a fast relay's profiles show
    /// without waiting for a slow one) — callers must tolerate repeat calls.
    /// Does not disturb a Global search running in the Search tab.
    func globalSearch(query: String, completion: @escaping (GlobalSearchResults) -> Void) {
        mentionSearchSession?.cancel()
        mentionSearchSession = nil
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let relays = SearchRelaySettings.relays.compactMap { URL(string: $0) }
        guard trimmed.count >= 2, !relays.isEmpty else {
            completion(GlobalSearchResults())
            return
        }
        var request = GlobalSearchSession.Request(query: trimmed, searchRelays: relays, deviceRelay: nil)
        request.includeDevice = false
        let session = GlobalSearchSession(request: request) { [weak self] snapshot in
            guard let self = self else { return }
            self.addMissingProfiles(snapshot.profiles)
            if snapshot.isFinished { self.mentionSearchSession = nil }
            completion(GlobalSearchResults(profiles: snapshot.profiles, notes: snapshot.notes,
                                           isFinished: snapshot.isFinished))
        }
        mentionSearchSession = session
        session.start()
    }

    /// Adds the found profiles the cache does not hold yet, in ONE write to
    /// `profiles`. Writing them one by one copied the whole cache on every
    /// insert (`profiles` has a `didSet`) and redrew every screen watching
    /// it each time: the largest main-thread cost of a search on a
    /// 10k-profile cache (Mac search speed, 2026-12-09).
    func addMissingProfiles(_ found: [FeedProfile]) {
        var next = profiles
        var added = false
        for profile in found where next[profile.pubkey] == nil {
            next[profile.pubkey] = profile
            added = true
        }
        if added { profiles = next }
    }

    /// Stops the Search tab's Global search. No update arrives after this.
    func cancelGlobalSearch() {
        globalSearchSession?.cancel()
        globalSearchSession = nil
    }

    /// Searches everything the embedded relay has stored, not just whatever the
    /// feed subscription has already loaded into memory.
    ///
    /// Three things this has to get right:
    ///
    /// 1. **Every route.** haven serves several stores off one port and they
    ///    hold different things: `/` is the outbox and only ever accepts events
    ///    the owner signed (`MustBeWhitelistedToPost`), the follows' notes live
    ///    on `/feed`, and notes that tag the owner live on `/inbox`. Searching
    ///    `/` alone means searching your own posts.
    /// 2. **Paging.** The LMDB backend honours a limit only up to 1500 and
    ///    quietly drops anything larger to 375 — see `LocalRelaySearchPlan`. A
    ///    single REQ cannot cover the store, so each route/kind is paged with an
    ///    `until` cursor until it runs dry.
    /// 3. **Finishing on EOSE.** The relay is on-box and answers in
    ///    milliseconds; a fixed timer would make every search take that long.
    ///    The timeout below is a fallback for a socket that never replies.
    ///
    /// The relay's backends no-op any filter with `search` set, so matching is
    /// done client-side; profiles already in the in-memory cache are matched too,
    /// because no local store holds anyone else's kind 0. A note matches on its
    /// text OR on its author's profile, so searching a person's name finds what
    /// they wrote and not just their profile card.
    ///
    /// - Parameters:
    ///   - noteKinds: the note kinds to read. Kind 1 by default; the Vault's
    ///     search adds articles, highlights and media.
    ///   - allTerms: every word must appear, in any order, and an article's
    ///     title and summary count — Global search's matching. Off by
    ///     default: one phrase, as typed, in the text.
    ///   - authors: only these authors' profiles and notes (the Vault's My
    ///     notes). nil searches everyone.
    func localRelaySearch(query: String,
                          relayURL: URL,
                          noteKinds: [Int] = [1],
                          allTerms: Bool = false,
                          authors: [String]? = nil,
                          completion: @escaping (GlobalSearchResults) -> Void) {
        cancelLocalRelaySearch()

        guard let matcher = allTerms ? LocalSearchMatcher(allTermsOf: query) : LocalSearchMatcher(query: query) else {
            completion(GlobalSearchResults())
            return
        }

        let base = relayURL.absoluteString
        let routes = [base, base + "/feed", base + "/inbox"].compactMap { URL(string: $0) }

        let session = LocalRelaySearchSession(matcher: matcher, routes: routes, noteKinds: noteKinds,
                                              authors: authors) { [weak self] results in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.addMissingProfiles(results.profiles)
                completion(results)
            }
        }
        localSearchSession = session
        session.addCachedProfiles(profiles)
        session.start()
    }

    /// Tears down any in-flight local relay search connections.
    func cancelLocalRelaySearch() {
        localSearchSession?.cancel()
        localSearchSession = nil
    }
}
