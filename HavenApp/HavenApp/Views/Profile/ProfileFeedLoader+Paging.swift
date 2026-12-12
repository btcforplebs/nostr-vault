import SwiftUI
import Combine

extension ProfileFeedLoader {
    // MARK: - Follower pages

    /// Asks every relay for the next 100 lists naming this profile, older
    /// than the oldest already seen; the first page, when none has been seen.
    /// Pages have their own connections: the Followers list covers the
    /// profile on iPhone, which stops the page's own load, and a page in
    /// flight must not hold up the notes behind 7 MB of contact lists.
    func loadMoreFollowers() {
        flushPendingNotes()
        let urls = profileRelayURLs
        guard followerPageSubId == nil, !followersExhausted, !urls.isEmpty else { return }
        var filter: [String: Any] = ["kinds": [3], "#p": [pubkey], "limit": 100]
        if let oldest = followerSeenAt.values.min() { filter["until"] = Int(oldest) - 1 }
        let subId = "followers-page-\(UUID().uuidString.prefix(6))"
        guard let data = try? JSONSerialization.data(withJSONObject: ["REQ", subId, filter] as [Any]),
              let str = String(data: data, encoding: .utf8) else { return }
        followerPageToken &+= 1
        let token = followerPageToken
        followerPageSubId = subId
        followerPagePending = Set(urls.indices)
        followerPageCountBefore = followerSeenAt.count

        for (relay, url) in urls.enumerated() {
            let client = WebSocketClient()
            // NIP-42 on your own relays: a refused REQ is signed for and sent again,
            // and its CLOSED is not the relay's answer.
            client.answerRelayAuth()
            followerClients.append(client)
            client.messageSubject
                .receive(on: parseQueue)
                .filter { [weak client] text in client?.closedAwaitsSignIn(frame: text) != true }
                .compactMap(ProfileRelayMessage.init)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] message in
                    self?.handleProfileNoteMessage(message, relay: relay)
                }
                .store(in: &followerCancellables)
            client.$connectionState
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak client] state in
                    if state == .error { self?.followerPageRelayAnswered(relay) }
                    if state == .connected { client?.send(text: str) }
                }
                .store(in: &followerCancellables)
            client.connect(url: url)
        }
        // Fallback only: a fresh connection and up to 7 MB, so longer than
        // the note pages get.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.finishFollowerPage(token: token) }
    }

    /// EOSE, CLOSED or a failed connection: that relay is done with the page.
    func followerPageRelayAnswered(_ relay: Int) {
        guard followerPagePending.remove(relay) != nil, followerPagePending.isEmpty else { return }
        finishFollowerPage(token: followerPageToken)
    }

    func finishFollowerPage(token: Int) {
        guard token == followerPageToken, followerPageSubId != nil else { return }
        flushPendingNotes()
        disconnectFollowerClients()
        followerPageSubId = nil
        followerPagePending.removeAll()
        if followerSeenAt.count > followerPageCountBefore {
            quietFollowerPages = 0
        } else {
            // Two empty rounds in a row, not one: a single quiet round is more
            // often a slow relay than the end of the list.
            quietFollowerPages += 1
            if quietFollowerPages >= 2 { followersExhausted = true }
        }
        followerPagesDone += 1
    }

    private func disconnectFollowerClients() {
        for client in followerClients { client.disconnect() }
        followerClients.removeAll()
        followerCancellables.removeAll()
    }

    // MARK: - Note pages

    /// Each relay is asked for the page below its own oldest post
    /// (`ProfilePagingCursors`), not below the page's: one sparse relay's
    /// 50 posts reach back weeks, and paging from there skipped the days
    /// the other relays held.
    ///
    /// Engine-down fallback only: while the engine runs it pages
    /// (`loadOlderFromEngine`).
    func loadOlderProfileNotes(engine: Bool = true) {
        if engine, loadOlderFromEngine() { return }
        guard !isLoadingOlderNotes, hasMoreNotes else { return }
        flushPendingNotes()
        // A relay that never answered is asked from the newest post known
        // (`ProfilePagingCursors.nextPage`), not the oldest.
        guard let newest = profileNotes.first ?? heldNotes.first else { return }
        guard !profileLinks.isEmpty else { return }
        let keys = profileLinks.map { Self.relayKey($0.url.absoluteString) }
        let page = cursors.nextPage(keys, newestKnown: Int64(newest.createdAt.timeIntervalSince1970))
        let asks: [(link: ProfileRelayLink, key: String, until: Int64)] = page.compactMap { ask in
            keys.firstIndex(of: ask.key).map { (profileLinks[$0], ask.key, ask.until) }
        }
        // No relay has anything older: whatever waits comes on now.
        guard !asks.isEmpty else {
            applyFloor()
            return
        }
        isLoadingOlderNotes = true

        olderPageToken &+= 1
        let token = olderPageToken
        let subId = "older-\(UUID().uuidString.prefix(6))"
        olderPageSubId = subId
        olderPageAnswers = 0
        olderPageExpected = asks.count
        olderPageRelays = Set(asks.map(\.key))
        olderPageVisibleBefore = currentSectionNotes.count
        olderPageSection = selectedSection

        // One subscription id for the whole page, so every relay's answer counts
        // toward the same page and the CLOSE below releases all of them. The
        // `until` is inclusive: posts in the cursor's own second come again
        // and are deduplicated, rather than lost at a page boundary.
        for ask in asks {
            cursors.beginRound(ask.key)
            let filter: [String: Any] = [
                "kinds": [1, 6, 30023, NIP88Poll.kind],
                "authors": [pubkey],
                "until": Int(ask.until),
                "limit": Self.openingNotesLimit
            ]
            ask.link.request(subId: subId, filters: [filter], keepOpen: false)
        }

        // Fallback only. Normally the page finishes when every relay has answered.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            self?.finishOlderPage(token: token)
        }
    }

    func finishOlderPage(token: Int) {
        guard token == olderPageToken, isLoadingOlderNotes else { return }
        flushPendingNotes()
        isLoadingOlderNotes = false
        if let subId = olderPageSubId {
            closeProfileSubscription(subId)
            olderPageSubId = nil
        }

        // Relays that never answered get a second chance on the next page;
        // a second silence in a row ends them (`ProfilePagingCursors`), so
        // one slow relay neither ends paging nor holds it open for good.
        cursors.endRounds(olderPageRelays)
        olderPageRelays.removeAll()
        applyFloor()
        let visibleGrew = currentSectionNotes.count > olderPageVisibleBefore

        // The scroll sentinel only fires again when the VISIBLE list grows. A page
        // that was entirely replies adds nothing to the Notes tab, so paging would
        // stop with history still left. Carry on ourselves — bounded, so one flick
        // of the scroll cannot walk the whole archive. An empty tab is left to
        // `autoPageEmptyTab` and its own cap: chaining here too re-armed that
        // cap after every run, so an empty tab paged about 70 times, not 8.
        guard hasMoreNotes,
              !visibleGrew,
              !currentSectionNotes.isEmpty,
              olderPageSection == selectedSection,
              autoPagedInARow < 8 else {
            autoPagedInARow = 0
            return
        }
        autoPagedInARow += 1
        loadOlderProfileNotes()
    }

    /// The paging subscriptions are one-shot, but nothing ever released them.
    /// Every page leaked one on every relay, and relays that cap concurrent REQs
    /// start refusing — which this screen then read as "no more notes".
    private func closeProfileSubscription(_ subId: String) {
        for link in profileLinks {
            link.close(subId: subId)
        }
    }

    func loadOlderTaggedNotes() {
        guard !isLoadingOlderTaggedNotes, hasMoreTaggedNotes else { return }
        flushPendingNotes()
        guard let oldest = taggedNotes.last else { return }
        guard !profileLinks.isEmpty else { return }
        isLoadingOlderTaggedNotes = true

        olderTaggedToken &+= 1
        let token = olderTaggedToken
        let subId = "older-tagged-\(UUID().uuidString.prefix(6))"
        olderTaggedSubId = subId
        olderTaggedAnswers = 0
        olderTaggedExpected = profileLinks.count
        olderTaggedCountBefore = taggedNotes.count
        olderTaggedVisibleBefore = buckets.tagged.count

        let filter: [String: Any] = [
            "kinds": [1, 6, 30023, NIP88Poll.kind],
            "#p": [pubkey],
            "until": Int(oldest.createdAt.timeIntervalSince1970),
            "limit": 50
        ]
        for link in profileLinks {
            link.request(subId: subId, filters: [filter], keepOpen: false)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            self?.finishOlderTaggedPage(token: token)
        }
    }

    func finishOlderTaggedPage(token: Int) {
        guard token == olderTaggedToken, isLoadingOlderTaggedNotes else { return }
        flushPendingNotes()
        isLoadingOlderTaggedNotes = false
        if let subId = olderTaggedSubId {
            closeProfileSubscription(subId)
            olderTaggedSubId = nil
        }

        let grew = taggedNotes.count > olderTaggedCountBefore
        // Tagged hides the profile owner's own notes, so a page can grow the pool
        // without adding a single visible row — same stall as the Notes tab.
        let visibleGrew = buckets.tagged.count > olderTaggedVisibleBefore

        if grew {
            quietOlderTaggedPages = 0
        } else {
            quietOlderTaggedPages += 1
            if quietOlderTaggedPages >= 2 { hasMoreTaggedNotes = false }
        }

        // An empty Tagged tab is left to `autoPageEmptyTab`, as above.
        guard hasMoreTaggedNotes,
              !visibleGrew,
              !buckets.tagged.isEmpty,
              selectedSection == .tagged,
              autoPagedTaggedInARow < 8 else {
            autoPagedTaggedInARow = 0
            return
        }
        autoPagedTaggedInARow += 1
        loadOlderTaggedNotes()
    }

    func disconnectClients() {
        for link in profileLinks {
            link.disconnect()
        }
        profileLinks.removeAll()
        askedRelays.removeAll()
        profileCancellables.removeAll()
    }
}
