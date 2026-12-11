import Foundation

/// Following's REQs in 100-author filters, its per-relay page cursors, the
/// gap rounds after a capped reopen, and relays that refuse it. The rules
/// live in `FeedChunkPaging.swift`; this wires them to the sockets.
extension FeedService {
    /// Whether the primary REQ to `label` asks for follows (Following, or
    /// Media's Following), so it is split into chunks.
    func isChunkedFollowingRelay(_ label: String) -> Bool {
        let isFollowingLike = isFollowSetMode || (feedMode == .media && mediaFeedMode == .following)
        return isFollowingLike && label != localInboxURL?.absoluteString
    }

    /// The chunks a relay is asked for: its outbox follows, or everyone.
    func followingChunks(forRelayKey key: String) -> [[String]] {
        FeedAuthorChunks.chunks(followAuthors(forRelayKey: key))
    }

    /// The primary REQ's filters for a Following relay, one per chunk, and
    /// its window opened so the answers are counted per chunk.
    func followingPrimaryFilters(base: [String: Any], label: String, subId: String,
                                 since: Int64, limit: Int) -> [[String: Any]] {
        let chunks = followingChunks(forRelayKey: label)
        let isResume = subscriptionRoundSince > 0
        chunkWindows.open(relay: label, subId: subId, kind: isResume ? .resume : .first,
                          chunks: chunks, limit: limit, since: since)
        return FeedAuthorChunks.filters(base: base, chunks: chunks)
    }

    /// An older page's filters for a Following relay: each chunk from its own
    /// cursor, chunks with nothing older left out. Empty = nothing to ask.
    func followingPageFilters(base: [String: Any], label: String, subId: String,
                              fallbackUntil: Int64, since: Int64, limit: Int) -> [[String: Any]] {
        let chunks = followingChunks(forRelayKey: label)
        let untils = chunkWindows.pageUntils(relay: label, chunks: chunks, fallback: fallbackUntil)
        var asked: [Int: Int64?] = [:]
        var filters: [[String: Any]] = []
        for (i, until) in untils.enumerated() {
            guard let until else { continue }
            asked[i] = until
            var filter = base
            filter["authors"] = chunks[i]
            filter["until"] = until
            filters.append(filter)
        }
        guard !filters.isEmpty else { return [] }
        chunkWindows.open(relay: label, subId: subId, kind: .page, chunks: chunks,
                          asked: asked, limit: limit, since: since)
        return filters
    }

    /// Whether `url` has anything older to give: any chunk not finished.
    func hasOlderFollowingPage(url: URL, fallbackUntil: Int64) -> Bool {
        let key = url.absoluteString
        guard isChunkedFollowingRelay(key) else { return true }
        let chunks = followingChunks(forRelayKey: key)
        return chunks.isEmpty
            || chunkWindows.pageUntils(relay: key, chunks: chunks, fallback: fallbackUntil).contains { $0 != nil }
    }

    /// Off the main thread, for every frame on a feed socket: counts notes per
    /// chunk, and on a window's EOSE or CLOSED moves its cursors, starts the
    /// next gap round, or plans around a relay that refused.
    nonisolated func trackChunkFrame(type: String, json: [Any], relayKey: String) {
        guard json.count >= 2, let subId = json[1] as? String else { return }
        switch type {
        case "EVENT":
            guard json.count >= 3, let ev = json[2] as? [String: Any],
                  let pubkey = ev["pubkey"] as? String, let createdAt = ev["created_at"] as? Int64 else { return }
            chunkWindows.record(relay: relayKey, subId: subId, author: pubkey, createdAt: createdAt)
        case "EOSE":
            let gaps = chunkWindows.close(relay: relayKey, subId: subId)
            let isGap = subId.hasPrefix("gap")
            guard !gaps.isEmpty || isGap else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if isGap { self.closeSubscription(subId, onRelay: relayKey) }
                // The feed changed since this window opened: its chunk indices
                // mean nothing against the new chunk list (Tron, #3466).
                guard FeedSpeedPolicy.feedSubGeneration(of: subId) == self.feedSubGeneration else { return }
                self.sendGapRound(gaps, relayKey: relayKey)
            }
        case "CLOSED":
            chunkWindows.close(relay: relayKey, subId: subId, answered: false)
            let reason = json.count >= 3 ? (json[2] as? String ?? "") : ""
            guard subId.hasPrefix("feed-"), FeedChunkWindows.isRefusal(reason) else { return }
            DispatchQueue.main.async { [weak self] in self?.followRelayRefused(relayKey) }
        default:
            return
        }
    }

    /// The next round of a capped reopen's gap: the full chunks again, each
    /// from its own oldest note down to the reopen point, on the live socket.
    /// A sub id outside `feed-` keeps its EOSE out of the load count.
    func sendGapRound(_ gaps: [FeedChunkWindows.GapAsk], relayKey: String) {
        guard let round = gaps.first?.round, !relayKey.hasPrefix("page-"),
              let client = feedClients[relayKey], client.connectionState == .connected,
              isChunkedFollowingRelay(relayKey) else { return }
        let chunks = followingChunks(forRelayKey: relayKey)
        var asked: [Int: Int64?] = [:]
        var filters: [[String: Any]] = []
        let limit = 500
        for gap in gaps where gap.chunk < chunks.count {
            asked[gap.chunk] = gap.until
            filters.append(["kinds": primaryFeedKinds, "authors": chunks[gap.chunk],
                            "since": gap.since, "until": gap.until, "limit": limit])
        }
        guard !filters.isEmpty, let since = gaps.first?.since else { return }
        let subId = "gap\(round)-" + FeedSpeedPolicy.feedSubId(generation: feedSubGeneration,
                                                              relaySuffix: Self.feedSubSuffix(relayKey))
        chunkWindows.open(relay: relayKey, subId: subId, kind: .gap(round: round), chunks: chunks,
                          asked: asked, limit: limit, since: since)
        var req: [Any] = ["REQ", subId]
        req.append(contentsOf: filters as [Any])
        if let data = try? JSONSerialization.data(withJSONObject: req),
           let text = String(data: data, encoding: .utf8) {
            client.send(text: text)
        }
    }

    func closeSubscription(_ subId: String, onRelay key: String) {
        guard let client = feedClients[key],
              let data = try? JSONSerialization.data(withJSONObject: ["CLOSE", subId]),
              let text = String(data: data, encoding: .utf8) else { return }
        client.send(text: text)
    }

    /// A follow's relay refused Following's REQ (CLOSED, not a rate limit):
    /// its follows are asked elsewhere from the next plan on. Only relays
    /// the plan picked; your own relays are yours to fix.
    func followRelayRefused(_ key: String) {
        let url = FeedChunkWindows.relayKey(key)
        guard outboxPlan[url] != nil, !refusedRelayKeys.contains(url) else { return }
        refusedRelays[url] = Date()
        reconcileFeedSubscriptions()
    }
}

extension FeedService {
    /// For Following's public-relays card: follows with no usable relay
    /// list, or nil while lists are still on their way.
    func followsWithoutRelayList() -> Int? {
        guard !followedPubkeys.isEmpty else { return nil }
        // Asks the missing lists (once per session) if nothing has yet.
        requestRelayLists(for: Set(followedPubkeys))
        return FollowingPublicRelays.unlistedCount(
            follows: followedPubkeys, writeRelays: NostrService.shared.outboxRelays,
            askedAt: relayListRequested, unreachable: Array(unservingRelayKeys),
            now: Date().timeIntervalSince1970)
    }
}
