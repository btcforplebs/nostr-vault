import Foundation

/// The engine's load calls (haven-go `relay_loads.go`, lane E3), for lane
/// A-L: the app reads the Vault and asks the engine for "more". The engine
/// picks the relays (NIP-65 Router), merges the REQs (Planner), keeps one
/// cursor per relay and filter chunk, checks every id and signature, and
/// stores feed kinds in the Vault's /feed, where the app's open /feed REQs
/// see them arrive. Twin of Android's `relayloading/EngineLoads.kt`.
///
/// Every call blocks up to 20 s in the engine, so each runs off main, at
/// most 6 at a time. nil means the engine can't answer (not
/// running, importing): the caller keeps its old path.
enum EngineLoads {
    /// At most 6 at a time: each blocks a thread up to 20 s, and fast thread
    /// taps (two calls each) must not take every worker thread.
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.havenapp.engineloads"
        q.maxConcurrentOperationCount = 6
        q.qualityOfService = .userInitiated
        return q
    }()

    /// Whether the in-process engine is up to answer. Main thread.
    @MainActor static var running: Bool {
        let relay = RelayProcessManager.shared
        return relay.state == .running && relay.isRunning && !relay.isBooting && !relay.isImporting
    }

    /// The next page older than `until` (unix seconds) of `feed` ("following") into /feed.
    static func loadOlder(feed: String, until: Int64) async -> LoadResult? {
        await call { withCStrings([feed]) { LoadOlderC($0[0], until) } }.flatMap(LoadResult.parse)
    }

    /// The next page older than `until` of `pubkey`'s notes into /feed.
    static func loadProfile(pubkey: String, until: Int64) async -> LoadResult? {
        await call { withCStrings([pubkey]) { LoadProfileC($0[0], until) } }.flatMap(LoadResult.parse)
    }

    /// The next page older than `until` of `authors`' notes of `kinds` (nil:
    /// the feed kinds), continuing scroll `scroll` (nil: one per author set
    /// and kinds). The owner's, the vault accounts' and the owner's follows'
    /// notes go to /feed; every other note comes back in `events`.
    static func loadPosts(authors: [String], kinds: [Int]?, until: Int64, scroll: String? = nil) async -> LoadResult? {
        var req: [String: Any] = ["authors": authors, "until": until]
        if let kinds { req["kinds"] = kinds }
        if let scroll { req["scroll"] = scroll }
        guard let data = try? JSONSerialization.data(withJSONObject: req),
              let arg = String(data: data, encoding: .utf8) else { return nil }
        return await call { withCStrings([arg]) { LoadPostsC($0[0]) } }.flatMap(LoadResult.parse)
    }

    /// `id`'s replies, reactions, reposts and zaps, and the note itself when
    /// nothing here has it. `author` and `hint` may be nil.
    static func loadThread(id: String, author: String?, hint: String?) async -> LoadResult? {
        await call { withCStrings([id, author ?? "", hint ?? ""]) { LoadThreadC($0[0], $0[1], $0[2]) } }
            .flatMap(LoadResult.parse)
    }

    /// The directory's relay lists for `pubkeys`, fetched when missing.
    static func relayListsFor(_ pubkeys: [String]) async -> [String: EngineRelayLists]? {
        let unique = Array(Set(pubkeys.filter { $0.count == 64 })).sorted()
        if unique.isEmpty { return [:] }
        guard let data = try? JSONSerialization.data(withJSONObject: unique),
              let arg = String(data: data, encoding: .utf8) else { return nil }
        return await call { withCStrings([arg]) { RelayListsForC($0[0]) } }.flatMap { text in
            let lists = EngineRelayLists.parse(text)
            if lists == nil { LoadTiming.note("engine relay lists: error answer") }
            return lists
        }
    }

    /// Runs one blocking engine call on `queue` and hands back its JSON.
    private static func call(_ native: @escaping () -> UnsafeMutablePointer<CChar>?) async -> String? {
        await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            queue.addOperation {
                guard let ptr = native() else { cont.resume(returning: nil); return }
                let text = String(cString: ptr)
                free(ptr)
                cont.resume(returning: text)
            }
        }
    }
}

/// A load call's answer (haven-go `loadResult`).
struct LoadResult {
    /// New notes written to /feed.
    let stored: Int
    /// Every relay has nothing older.
    let done: Bool
    /// Relays asked.
    let relays: Int
    /// Authors no usable relay could be asked for.
    let unreached: [String]
    /// Found but not written to /feed (loadThread: everything found), id- and
    /// signature-checked.
    let events: [[String: Any]]
    /// The oldest created_at among the notes this call brought (0: none):
    /// where the page reached, so the next page asks from there.
    let oldest: Int64

    /// nil for an error answer (engine not running, bad input).
    static func parse(_ text: String) -> LoadResult? {
        guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return nil }
        if let error = o["error"] as? String, !error.isEmpty {
            LoadTiming.note("engine load: \(error)")
            return nil
        }
        return LoadResult(
            stored: o["stored"] as? Int ?? 0,
            done: o["done"] as? Bool ?? false,
            relays: o["relays"] as? Int ?? 0,
            unreached: o["unreached"] as? [String] ?? [],
            events: o["events"] as? [[String: Any]] ?? [],
            oldest: (o["oldest"] as? NSNumber)?.int64Value ?? 0
        )
    }
}
