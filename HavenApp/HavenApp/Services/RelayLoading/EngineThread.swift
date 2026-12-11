import Foundation

/// A thread's notes through the engine (lane A-L, twin of Android's
/// `relayloading/EngineThread.kt`). For each asked note the engine asks the
/// replies route (your read relays, 3 of the author's read relays, the hint)
/// for its replies, reactions, reposts and zaps, and the note itself when
/// nothing here has it (hint, then 3 of the author's write relays, then the
/// indexers). The author's relay list comes from the directory, so a missing
/// list no longer costs the open a round trip, and asks made together are
/// merged per relay by the engine's planner.
enum EngineThread {
    /// At most this many notes of one thread are asked of the engine.
    static let maxIds = 4

    struct Ask {
        let id: String
        let author: String?
        let hint: String?
    }

    /// Every event the engine found for `asks`, id- and signature-checked,
    /// once per id, as `["EVENT", subId, event]` frames for the screen's own
    /// relay-message handler. nil when the engine couldn't answer.
    static func frames(_ asks: [Ask], subId: String) async -> [(id: String, frame: String)]? {
        var seen = Set<String>()
        let unique = asks.filter { $0.id.count == 64 && seen.insert($0.id).inserted }.prefix(maxIds)
        guard !unique.isEmpty else { return [] }
        let started = Date()
        let answers = await withTaskGroup(of: LoadResult?.self) { group in
            for ask in unique {
                group.addTask { await EngineLoads.loadThread(id: ask.id, author: ask.author, hint: ask.hint) }
            }
            var all: [LoadResult?] = []
            for await answer in group { all.append(answer) }
            return all
        }
        let found = answers.compactMap { $0 }
        if found.isEmpty { return nil }
        var ids = Set<String>()
        var out: [(id: String, frame: String)] = []
        for ev in found.flatMap(\.events) {
            guard let id = ev["id"] as? String, ids.insert(id).inserted,
                  let data = try? JSONSerialization.data(withJSONObject: ["EVENT", subId, ev] as [Any]),
                  let text = String(data: data, encoding: .utf8) else { continue }
            out.append((id, text))
        }
        LoadTiming.note("thread \(unique[unique.startIndex].id.prefix(8)): \(out.count) events from \(found.map(\.relays).reduce(0, +)) relay asks in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return out
    }
}
