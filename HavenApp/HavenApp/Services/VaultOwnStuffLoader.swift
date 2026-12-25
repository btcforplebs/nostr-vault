import Foundation

/// Reads the notes behind your reposts, likes and bookmarks (`VaultOwnStuff`)
/// so the Vault's search can match them beside what you wrote. Reposts and
/// likes come from this device's relay; bookmarks from `BookmarkService`
/// (your list, public and private). A list is kept a minute, so typing does
/// not re-read it per word.
@MainActor
final class VaultOwnStuffLoader {
    static let shared = VaultOwnStuffLoader()

    private var kept: (me: String, at: Date, notes: [FeedNote])?
    private var inFlight: (me: String, task: Task<[FeedNote], Never>)?

    /// Every note you reposted, liked or bookmarked that can be read, newest
    /// reaction first, each once. Only `kinds`.
    func notes(me: String, relayURL: URL?, kinds: Set<Int>) async -> [FeedNote] {
        let all = await load(me: me, relayURL: relayURL)
        return all.filter { kinds.contains($0.kind) }
    }

    /// Whether the next `notes` answers from memory, with nothing to wait for.
    func isReady(me: String) -> Bool {
        guard let kept else { return false }
        return kept.me == me && Date().timeIntervalSince(kept.at) < 60
    }

    private func load(me: String, relayURL: URL?) async -> [FeedNote] {
        if let kept, isReady(me: me) { return kept.notes }
        if let inFlight, inFlight.me == me { return await inFlight.task.value }
        let task = Task { await Self.read(me: me, relayURL: relayURL) }
        inFlight = (me, task)
        let notes = await task.value
        if inFlight?.me == me { inFlight = nil }
        kept = (me, Date(), notes)
        return notes
    }

    private static func read(me: String, relayURL: URL?) async -> [FeedNote] {
        var notes: [FeedNote] = []
        var seen = Set<String>()
        func add(_ note: FeedNote) { if seen.insert(note.id).inserted { notes.append(note) } }

        if let relayURL {
            let base = relayURL.absoluteString
            let routes = [base, base + "/feed", base + "/inbox"]
            // Your own events live on the outbox route. The relay caps one
            // read at 1500 (LocalRelaySearchPlan), so this is your newest
            // 1500 of each kind.
            var pointers: [NostrEvent] = []
            for kind in VaultOwnStuff.pointerKinds {
                pointers += await NostrService.shared.fetchEvents(
                    filter: ["kinds": [kind], "authors": [me], "limit": 1500], from: [base], includeLoopback: true)
            }
            pointers.sort { $0.created_at > $1.created_at }
            var wanted: [String] = []
            for event in pointers where event.pubkey.lowercased() == me.lowercased() {
                if event.kind != 7, let carried = VaultOwnStuff.embedded(inRepost: event.content) {
                    add(FeedNote(id: carried.id, pubkey: carried.pubkey, content: carried.content,
                                 createdAt: Date(timeIntervalSince1970: TimeInterval(carried.createdAt)),
                                 tags: carried.tags, kind: carried.kind))
                } else if let id = VaultOwnStuff.targetID(tags: event.tags), !seen.contains(id) {
                    wanted.append(id)
                }
            }
            var order = Set<String>()
            wanted = wanted.filter { order.insert($0).inserted }
            for start in stride(from: 0, to: wanted.count, by: 200) {
                let chunk = Array(wanted[start..<min(start + 200, wanted.count)])
                let found = await NostrService.shared.fetchEvents(filter: ["ids": chunk], from: routes,
                                                                  includeLoopback: true)
                let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for id in chunk { if let event = byID[id] { add(note(event)) } }
            }
        }

        let bookmarks = BookmarkService.shared
        await bookmarks.refresh()
        let hidden = await bookmarks.privateEntries()
        let entries = bookmarks.publicEntries + hidden
        let events = await bookmarks.events(for: entries, privately: Set(hidden))
        for entry in entries { if let event = events[entry] { add(note(event)) } }
        return notes
    }

    private static func note(_ event: NostrEvent) -> FeedNote {
        FeedNote(id: event.id, pubkey: event.pubkey, content: event.content,
                 createdAt: event.createdAtDate, tags: event.tags, kind: event.kind)
    }
}
