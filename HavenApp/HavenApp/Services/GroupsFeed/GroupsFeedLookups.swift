import Foundation

/// The quoted posts and reply parents the Groups feed's rows ask for: put
/// together for a moment, then asked for in one go on the feed's own line.
/// One the relay doesn't have shows as not found.
@MainActor
final class GroupsFeedLookups {
    private var wanted: [String] = []
    private var asked: [String: Set<String>] = [:]
    /// Marked "not found" here, handed back when the line closes so another
    /// feed may still look them up its own way.
    private var marked = Set<String>()
    private var turn = 0
    private var gathering: Task<Void, Never>?

    func want(_ id: String, ask: @escaping (String, [[String: Any]]) -> Void) {
        let feed = FeedService.shared
        guard feed.findNote(id: id) == nil, !wanted.contains(id), !asked.values.contains(where: { $0.contains(id) }),
              id.hasPrefix(QuoteReference.coordinatePrefix) || QuoteReference.isEventId(id) else { return }
        wanted.append(id)
        guard gathering == nil else { return }
        gathering = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 80_000_000)
            guard let self, !Task.isCancelled else { return }
            self.gathering = nil
            self.send(ask)
        }
    }

    private func send(_ ask: (String, [[String: Any]]) -> Void) {
        let batch = Array(wanted.prefix(60))
        wanted.removeFirst(batch.count)
        guard !batch.isEmpty else { return }
        let ids = batch.filter { !$0.hasPrefix(QuoteReference.coordinatePrefix) }
        var filters: [[String: Any]] = ids.isEmpty ? [] : [["ids": ids]]
        for id in batch where id.hasPrefix(QuoteReference.coordinatePrefix) {
            guard let (kind, pubkey, d) = QuoteReference.parseCoordinate(id), filters.count < 8 else { continue }
            filters.append(["kinds": [kind], "authors": [pubkey], "#d": [d], "limit": 1])
        }
        turn += 1
        let sub = "gf-find-\(turn)"
        asked[sub] = Set(batch)
        if filters.isEmpty { ended(sub); return }
        ask(sub, filters)
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.ended(sub) }
    }

    func found(_ event: [String: Any]) {
        let id = event["id"] as? String ?? ""
        let match = asked.values.lazy.flatMap { $0 }.first { wanted in
            wanted == id || (wanted.hasPrefix(QuoteReference.coordinatePrefix)
                && QuoteReference.matcher(for: wanted).matches(id: id, kind: event["kind"] as? Int ?? -1,
                                                               pubkey: event["pubkey"] as? String ?? "",
                                                               tags: event["tags"] as? [[String]] ?? []))
        }
        guard let match else { return }
        for sub in asked.keys { asked[sub]?.remove(match) }
        // handleParentNoteFetch takes only what was asked for.
        FeedService.shared.fetchingNoteIds.insert(match)
        FeedService.shared.handleParentNoteFetch(event)
    }

    /// Answered, or out of time: the rest isn't on this relay.
    func ended(_ sub: String) {
        guard let missing = asked.removeValue(forKey: sub) else { return }
        let feed = FeedService.shared
        for id in missing where feed.findNote(id: id) == nil {
            feed.fetchingNoteIds.remove(id)
            feed.unavailableNoteIds.insert(id)
            marked.insert(id)
        }
    }

    func end() {
        gathering?.cancel()
        gathering = nil
        wanted = []
        asked = [:]
        for id in marked { FeedService.shared.unavailableNoteIds.remove(id) }
        marked = []
    }
}
