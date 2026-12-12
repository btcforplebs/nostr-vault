import Foundation

/// Fetched parent notes waiting to go into `FeedService.parentNotesCache`.
///
/// The cache is `@Published`, so every single write copies the whole
/// dictionary and redraws everything that watches the feed. Parents arrive in
/// bursts (a return to the app, a fresh page of replies), and writing them one
/// at a time jammed the main thread: build 107 was killed by the watchdog on
/// that line (RESEARCH/NV_IPHONE_MAIN_THREAD_109_2026_12_11.md). Arrivals wait
/// here and go in together, as one write.
///
/// Lookups must read this as well as the cache, so a note that has arrived is
/// found at once and is never fetched or added twice.
struct ParentNoteBatch<Note> {
    private(set) var pending: [String: Note] = [:]

    var isEmpty: Bool { pending.isEmpty }
    var count: Int { pending.count }

    subscript(id: String) -> Note? { pending[id] }

    func first(where match: (Note) -> Bool) -> Note? {
        pending.values.first(where: match)
    }

    mutating func add(_ note: Note, id: String) {
        pending[id] = note
    }

    mutating func remove(_ id: String) {
        pending.removeValue(forKey: id)
    }

    /// The cache was emptied (account switch, reset, memory warning): what is
    /// waiting belongs to the state that was just thrown away.
    mutating func drop() {
        pending.removeAll(keepingCapacity: true)
    }

    /// Everything waiting, added to `cache`, except ids `skip` refuses (a note
    /// deleted while it waited). A waiting note replaces an older copy under
    /// the same id, as the one-at-a-time write did. The batch is empty after.
    mutating func merged(into cache: [String: Note], skip: (String) -> Bool = { _ in false }) -> [String: Note] {
        guard !pending.isEmpty else { return cache }
        var out = cache
        out.reserveCapacity(cache.count + pending.count)
        for (id, note) in pending where !skip(id) { out[id] = note }
        pending.removeAll(keepingCapacity: true)
        return out
    }
}
