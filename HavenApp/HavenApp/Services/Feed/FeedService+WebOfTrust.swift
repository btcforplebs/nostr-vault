import Foundation
import Combine
import SwiftUI

extension FeedService {
    /// The open account's own `wot_cache_<hex>.json`, or the pooled
    /// `wot_cache.json` while that is missing or built at another level or
    /// bar than the account has now (`WotFiles.feedCacheURL`).
    var feedWotCacheURL: URL {
        let config = ConfigService.shared.config
        return WotFiles.feedCacheURL(in: ConfigService.shared.relayDataDir, owner: ConfigService.shared.activeAccountHexPubkey,
                                     reach: config.reach(for: config.reachAccountNpub))
    }

    /// Loads WOT pubkeys from the relay's cached `wot_cache.json` file.
    /// The relay computes this graph (owner -> follows -> follows-of-follows,
    /// filtered by minimum follower count) and persists it to disk.
    /// The graph is read here, on the caller's thread as before; the links
    /// file the account web counts from is several MB, so it is parsed off
    /// the main thread (`loadWotLinksInBackground`).
    func loadWotPubkeys() {
        let cacheURL = feedWotCacheURL
        wotCacheStamp = (cacheURL.path, WotFiles.stamp(cacheURL: cacheURL))
        // No links yet (the first read): parse them here, so the first paint
        // of the Vault list, which only re-filters on events, gets the
        // account web and not the pooled one (Tron 2011 re-review should-fix).
        // Later reloads parse them off the main thread.
        let firstLinks = !trustedWebMemo.hasLinks
        let linksModified = firstLinks ? WotFiles.modified(WotFiles.linksURL(beside: cacheURL)) : nil
        let read = FeedFilterEngine.readWotCache(from: cacheURL, ownerHex: ConfigService.shared.activeAccountHexPubkey,
                                                 readLinks: firstLinks)
        if firstLinks, read?.links != nil {
            // An older off-main parse still in flight must not land over these.
            wotLinksReads += 1
            wotLinksStamp = linksModified
            applyWotCache(read, path: cacheURL.path, withLinks: true, owner: ConfigService.shared.activeAccountHexPubkey)
            return
        }
        applyWotCache(read, path: cacheURL.path)
        if let read { loadWotLinksInBackground(cacheURL: cacheURL, depth: read.depth) }
    }

    /// `loadWotPubkeysIfChanged()` with the file read and parsed off the main
    /// thread. Opening the WoT tab read it on the main thread and hung it for
    /// about 1.2 s (Tom's perf sweep 11-01 #2).
    func loadWotPubkeysInBackgroundIfChanged() async {
        guard WotFiles.needsRead(loaded: wotCacheStamp, cacheURL: feedWotCacheURL) else { return }
        await loadWotPubkeysInBackground()
    }

    /// `loadWotPubkeys()` with the file read and parsed off the main thread.
    func loadWotPubkeysInBackground() async {
        let cacheURL = feedWotCacheURL
        let owner = ConfigService.shared.activeAccountHexPubkey
        let modified = WotFiles.stamp(cacheURL: cacheURL)
        let linksModified = WotFiles.modified(WotFiles.linksURL(beside: cacheURL))
        wotLinksReads += 1
        let readNumber = wotLinksReads
        let read = await Task.detached(priority: .userInitiated) {
            FeedFilterEngine.readWotCache(from: cacheURL, ownerHex: owner)
        }.value
        // An account switch while it was read: that account's load runs on its own.
        guard owner == ConfigService.shared.activeAccountHexPubkey else { return }
        wotCacheStamp = (cacheURL.path, modified)
        // A newer links parse already landed: keep its links.
        if readNumber == wotLinksReads { wotLinksStamp = linksModified }
        applyWotCache(read, path: cacheURL.path, withLinks: readNumber == wotLinksReads, owner: owner)
    }

    /// The links file for the graph just read, parsed off the main thread
    /// (Tron 2011 low 4). Until it lands the account web keeps the links it
    /// had; on a first read that is none, so the shared web for a moment.
    private func loadWotLinksInBackground(cacheURL: URL, depth: Int?) {
        let linksURL = WotFiles.linksURL(beside: cacheURL)
        let modified = (depth ?? 0) >= 3 ? WotFiles.modified(linksURL) : nil
        let owner = ConfigService.shared.activeAccountHexPubkey
        // Depth 2 counts no links; the same file again needs no new parse.
        if (depth ?? 0) < 3 || (modified != nil && modified == wotLinksStamp) {
            if (depth ?? 0) < 3, wotLinksStamp != nil {
                wotLinksStamp = nil
                trustedWebMemo.load(links: nil)
            } else if (depth ?? 0) >= 3 {
                // The same file read again (the pooled cache after a switch): its links serve this account too.
                trustedWebMemo.adoptLinks(owner: owner)
            }
            return
        }
        wotLinksReads += 1
        let readNumber = wotLinksReads
        Task { @MainActor [weak self] in
            let links = await Task.detached(priority: .userInitiated) {
                (try? Data(contentsOf: linksURL)).flatMap(TrustLinksIndex.parse)
            }.value
            guard let self, readNumber == self.wotLinksReads else { return }
            self.wotLinksStamp = modified
            self.trustedWebMemo.load(links: links, owner: owner)
            // Feeds and the Vault list redraw on the graph; tell them it changed.
            self.wotPubkeys = self.wotPubkeys
            if self.isGlobalLikeMode { self.recomputeFilteredNotes() }
        }
    }

    private func applyWotCache(_ read: FeedFilterEngine.WotCache?, path: String, withLinks: Bool = false, owner: String? = nil) {
        // nil = could not read the cache; keep whatever graph we already have.
        // Empty = read fine, but the graph names nobody but the owner (a new
        // account with no follows). That is no trust data, and the Global feed
        // treats an empty set as "show everything" rather than filtering the
        // whole world out — so it must be applied, not skipped, or a previous
        // account's graph would linger after a switch.
        guard let read else {
            #if DEBUG
            print("FeedService: Could not read WOT cache from \(path)")
            #endif
            return
        }
        // Vouches first: $wotPubkeys fires in willSet, and its subscribers
        // read the vouches straight away.
        wotVouches = read.vouches
        // The links before the graph too: $wotPubkeys subscribers read the web.
        if withLinks {
            trustedWebMemo.load(links: read.links, depth: read.depth, owner: owner)
        } else {
            trustedWebMemo.load(depth: read.depth)
        }
        wotPubkeys = read.pubkeys
        wotCacheRead = true
        #if DEBUG
        print("FeedService: Loaded \(wotPubkeys.count) usable WOT pubkeys from cache")
        #endif
        // Re-filter if we're currently in global mode
        if isGlobalLikeMode {
            recomputeFilteredNotes()
        }
        // Read between the relay's two writes: the links still to come.
        // Watch for them, so the account web doesn't count from old ones all day.
        if !read.linksCurrent, wotRebuildWatchTimer == nil {
            startWotFilesWatch()
        }
    }

    /// `loadWotPubkeys()`, unless neither file changed since the last read.
    private func loadWotPubkeysIfChanged() {
        guard WotFiles.needsRead(loaded: wotCacheStamp, cacheURL: feedWotCacheURL) else { return }
        loadWotPubkeys()
    }

    /// After this account publishes a follow list, load the web the relay
    /// rebuilds from it as soon as the file is rewritten (`WotRebuildWatch`).
    /// Unfollowing everyone who brought someone in takes them out of Global
    /// then, not at the next mode switch.
    func watchForRebuiltWeb() {
        // Discovery's follows-of-follows tally is an hour-long cache of the
        // old list; the next Discovery visit counts again.
        extendedNetworkComputedAt = nil
        startWotFilesWatch()
    }

    /// Reload once either WoT file changes. If the links are still behind the
    /// cache after that read, the load starts a fresh watch for them.
    private func startWotFilesWatch() {
        wotRebuildWatchTimer?.invalidate()
        let cacheURL = feedWotCacheURL
        let watch = WotRebuildWatch(startedAt: Date(), stampAtStart: WotFiles.stamp(cacheURL: cacheURL))
        wotRebuildWatchTimer = Timer.scheduledTimer(withTimeInterval: WotRebuildWatch.interval, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self, self.wotRebuildWatchTimer === timer else {
                    timer.invalidate()
                    return
                }
                let step = watch.step(stamp: WotFiles.stamp(cacheURL: cacheURL), now: Date())
                guard step != .wait else { return }
                timer.invalidate()
                self.wotRebuildWatchTimer = nil
                if step == .reload { self.loadWotPubkeys() }
            }
        }
    }

    /// Who counts as inside your network in the Relay tab: the relay's trust
    /// graph plus your current follows. The graph is rebuilt about once a day,
    /// so without the follows someone you just followed stayed "outside".
    /// Just your follows while the graph isn't loaded: everyone else is outside.
    func relayTabTrustedPubkeys() -> Set<String> {
        if wotPubkeys.isEmpty { loadWotPubkeysIfChanged() }
        return feedTrustedPubkeys
    }

    /// `relayTabTrustedPubkeys()` for a list rebuild, which runs per arriving
    /// event: never reads the web's file on the main thread (V-A9). With no
    /// web loaded it judges by your follows and starts one read off the main
    /// thread; the lists rebuild when `$wotPubkeys` changes.
    func listTrustedPubkeys() -> Set<String> {
        if wotPubkeys.isEmpty {
            let step = WotListRead.step(graphEmpty: true,
                                        needsRead: WotFiles.needsRead(loaded: wotCacheStamp, cacheURL: feedWotCacheURL),
                                        readInFlight: wotListRead != nil)
            if step == .readOffMain {
                wotListRead = Task { [weak self] in
                    await self?.loadWotPubkeysInBackgroundIfChanged()
                    self?.wotListRead = nil
                }
            }
        }
        return feedTrustedPubkeys
    }

    /// Who counts as inside the web of `recipientHex`, one of this device's
    /// accounts (`AccountWeb.trusted(forRecipient:)`): the open account its
    /// own web, any other account the relay's pooled web. Alerts, the
    /// switcher badge and the Vault's other-account rows judge by this.
    func trustedPubkeys(for recipientHex: String) -> Set<String> {
        if wotPubkeys.isEmpty { loadWotPubkeysIfChanged() }
        let active = ConfigService.shared.activeAccountHexPubkey
        if recipientHex.isEmpty || recipientHex.lowercased() == active.lowercased() { return feedTrustedPubkeys }
        return pooledWotPubkeys()
    }

    /// The relay's pooled web, which judges this device's other accounts. The
    /// same set as `wotPubkeys` while the feed reads the pooled file; once it
    /// reads the open account's own file, the pooled one is read here, again
    /// only when it changes.
    func pooledWotPubkeys() -> Set<String> {
        guard WotFiles.isAccountCache(feedWotCacheURL) else { return wotPubkeys }
        let url = ConfigService.shared.relayDataDir.appendingPathComponent(WotFiles.pooledCacheName)
        let modified = WotFiles.modified(url)
        if let memo = pooledWotMemo, memo.modified == modified { return memo.pubkeys }
        let owner = ConfigService.shared.activeAccountHexPubkey
        // Unreadable: keep the last pooled web, or nobody (fails closed).
        let pubkeys = FeedFilterEngine.readWotCache(from: url, ownerHex: owner, readLinks: false)?.pubkeys
            ?? pooledWotMemo?.pubkeys ?? []
        pooledWotMemo = (modified, pubkeys)
        return pubkeys
    }

    /// The one rule every feed with a Global button follows (Global, Media,
    /// Articles, diVines, Recipes, Live, Marketplace): Global shows your Web of
    /// Trust until the shield is switched to Everyone. nil means everyone.
    /// Fails closed like the Global feed: with no graph yet, only follows pass.
    func globalTrustSet() -> Set<String>? {
        guard !ConfigService.shared.config.globalShowsEveryone else { return nil }
        if wotPubkeys.isEmpty { loadWotPubkeysIfChanged() }
        return feedTrustedPubkeys
    }

    /// Your web right now, the one set every Global view and the Relay tab
    /// filter against: the open account's own web out of the saved graph,
    /// plus your current follows (`AccountWeb`). The relay pools every
    /// account on the device into one graph; this counts only the open
    /// account's follows (Logen 2026-11-13). The graph is rebuilt about once a
    /// day, so without the follows someone you just followed stayed filtered
    /// out of Global until then. Only the follows while there is no graph, so
    /// Global still fails closed.
    var feedTrustedPubkeys: Set<String> {
        trustedWebMemo.web(saved: wotPubkeys, follows: followedPubkeys, scope: accountWebScope)
    }

    /// Who "you" are on this device and the bar the relay counted against.
    var accountWebScope: AccountWebScope {
        let config = ConfigService.shared
        let owners = config.whitelistedHexPubkeys.union([config.ownerHexPubkeyCached, config.activeAccountHexPubkey])
        return AccountWebScope(owners: owners.subtracting([""]),
                               minFollowers: config.config.reach(for: config.config.reachAccountNpub).minFollowers,
                               followsKnown: followsKnownForAccountWeb)
    }

    /// The open account's follows can be trusted as its own: confirmed by
    /// relays, or restored from this account's snapshot after a switch
    /// (Tron 2011 should-fix 3). A switch clears the relay confirmation, and
    /// offline it never came back, so the pooled web showed. A stale snapshot
    /// can only leave someone out for a moment: it fails closed.
    private var followsKnownForAccountWeb: Bool {
        followListIsKnown || ((hasAttemptedContactLoad || accountFollowsRestored) && !followedPubkeys.isEmpty)
    }

    /// REQ filters for a Global view under `trust`. Everyone: the filter as
    /// is. Web of Trust: the same filter asked twice, once restricted to
    /// trusted authors, so a page of strangers cannot crowd out the people
    /// the view will actually show, and once open, for trusted authors past
    /// the cap. The caller still drops untrusted authors from both.
    static func trustScopedFilters(_ base: [String: Any], trust: Set<String>?) -> [[String: Any]] {
        guard let trust, !trust.isEmpty else { return [base] }
        var byAuthor = base
        byAuthor["authors"] = Array(trust.sorted().prefix(trustedAuthorsCap))
        return [byAuthor, base]
    }

    /// True when the Global feed has a trust graph to filter against. The
    /// relay writes `wot_cache.json` shortly after first launch; an owner who
    /// follows nobody has no graph at all, because nothing but the owner's own
    /// follows may build one.
    var curatedGraphReady: Bool { !wotPubkeys.isEmpty }

    /// The real follow list has loaded for the active account: the same test
    /// Follow uses before it publishes. Until then `followedPubkeys` can read
    /// empty for someone who follows hundreds.
    var followListIsKnown: Bool {
        ContactManager.mayPublishFollowList(hasAttemptedLoad: hasAttemptedContactLoad,
                                            isLoading: isLoadingContacts,
                                            listConfirmed: contactListConfirmed)
    }

    /// The graph is built and names nobody: the owner follows no one yet.
    /// Feeds that fail closed say so, and the topic feed opens up (labelled)
    /// so there is somewhere to find people to follow.
    var hasNoWebOfTrustYet: Bool { wotCacheRead && wotPubkeys.isEmpty }

    /// Everyone around the user for ranking search and mention results after
    /// their follows: the relay's Web of Trust graph plus the extended network
    /// (follows of follows), whichever has loaded.
    var webOfTrustForRanking: Set<String> {
        wotPubkeys.union(extendedNetworkPubkeys)
    }

    /// Status text for a Global feed with no graph yet. Global fails closed, so
    /// without this the user would sit in front of an empty screen labelled
    /// "No notes found" and reasonably conclude the app is broken.
    var curatedGraphPendingStatus: String {
        waitsForFirstFollow
            ? "Follow people to build your web of trust"
            : "Building your web of trust…"
    }

    /// The graph names nobody and neither do your follows. Someone who has
    /// just followed is waiting for the relay's next rebuild, not for a follow.
    var waitsForFirstFollow: Bool {
        hasNoWebOfTrustYet && followedPubkeys.isEmpty
    }

    /// Re-read the trust graph until the relay has written one, then re-filter.
    /// Only runs while it would change what is on screen: a Global feed with an
    /// empty graph shows nothing at all.
    func pollForCuratedGraph() {
        curatedGraphPollTimer?.invalidate()
        curatedGraphPollAttempts = 0
        guard needsCuratedGraph, !curatedGraphReady else { return }

        connectionStatus = curatedGraphPendingStatus
        curatedGraphPollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self = self else {
                    timer.invalidate()
                    return
                }
                self.curatedGraphPollAttempts += 1
                // ~5 minutes: the relay rebuilds a graph that names nobody
                // every 2 minutes, so a first follow can take two rounds to
                // land. If it has not appeared by then the relay could not
                // reach its seed relays, and retrying forever just burns
                // battery behind a screen that is already honest.
                guard self.needsCuratedGraph, self.curatedGraphPollAttempts <= 100 else {
                    timer.invalidate()
                    self.curatedGraphPollTimer = nil
                    return
                }
                self.loadWotPubkeysIfChanged()
                if self.curatedGraphReady {
                    timer.invalidate()
                    self.curatedGraphPollTimer = nil
                    // Popular is computed by the relay, which withholds the
                    // feed entirely until the same graph exists — re-filtering
                    // an empty list would leave the user on "Building…"
                    // forever, so ask for it again now that it can be built.
                    if self.feedMode.localDvm?.needsTrustGraph == true {
                        self.loadLocalDvmFeed()
                        return
                    }
                    self.recomputeFilteredNotes()
                    self.resubscribeGlobalForNewGraph()
                    self.connectionStatus = self.filteredNotes.isEmpty ? "No notes found" : "Live"
                }
            }
        }
    }

    /// Ask every connected Global relay for the trusted authors now the graph
    /// has loaded: the primary REQ was built while the web was empty.
    private func resubscribeGlobalForNewGraph() {
        guard isGlobalLikeMode, let trust = globalTrustSet(), !trust.isEmpty else { return }
        for (key, client) in feedClients where !key.hasPrefix("page-") && client.connectionState == .connected {
            sendTrustedAuthorsSubscription(client: client, label: key, trust: trust)
        }
    }

    /// What a finished load reports. "Live" over an empty Global that is
    /// still waiting for its graph read as a feed that works and has nothing.
    var liveOrPendingStatus: String {
        filteredNotes.isEmpty && globalAwaitsGraph ? curatedGraphPendingStatus : "Live"
    }

    /// Global is filtering by a web of trust that has not loaded yet.
    var globalAwaitsGraph: Bool {
        isGlobalLikeMode && !curatedGraphReady && !ConfigService.shared.config.globalShowsEveryone
    }

    /// "No notes found" is a lie while the Global feed is waiting for its
    /// trust graph — there are plenty of notes, we just will not show notes we
    /// cannot vouch for.
    func emptyFeedStatus() -> String {
        if !filteredNotes.isEmpty { return "Live" }
        if needsCuratedGraph && !curatedGraphReady && !everyoneGlobal { return curatedGraphPendingStatus }
        return "No notes found"
    }

    /// Global with the shield on Everyone: no graph is needed to show it.
    private var everyoneGlobal: Bool {
        isGlobalLikeMode && ConfigService.shared.config.globalShowsEveryone
    }

    /// Feeds that cannot be rendered without the trust graph. Global filters
    /// against it here; Popular is scored against it inside the relay, which
    /// withholds the feed rather than ranking whatever the largest bot pool
    /// promoted. Both look identically broken — an empty list — without this.
    private var needsCuratedGraph: Bool {
        isGlobalLikeMode || feedMode.localDvm?.needsTrustGraph == true
    }
}
