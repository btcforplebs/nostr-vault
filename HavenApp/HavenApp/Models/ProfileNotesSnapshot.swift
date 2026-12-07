import Foundation

/// The newest posts of a profile from the last visit, drawn the moment it
/// opens again while the relays are asked for what is new. Reopening the
/// same person re-downloaded the same 50 posts and showed "Loading…" for
/// 0.3-0.8 s first (12-07 measure); now the page opens already filled.
/// Public posts only, kept in Caches (an account wipe empties it).
enum ProfileNotesSnapshot {
    /// Posts kept per profile: about a screen and a half, small enough to
    /// read on the main thread as the page opens.
    static let keep = 30
    /// Profiles kept in memory; the rest are read back from disk.
    static let memoryLimit = 40

    /// The posts worth keeping: this person's own (reposts included), newest
    /// first, `keep` at most.
    static func trimmed(_ notes: [FeedNote], owner: String, keep: Int = keep) -> [FeedNote] {
        Array(notes.filter { ($0.repostedBy ?? $0.pubkey) == owner }
            .sorted { $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id > $1.id }
            .prefix(keep))
    }

    /// Kept posts to take back off the page once the relays have answered.
    /// Paging asks for posts older than the oldest one on the page, so a
    /// kept post older than everything the relays sent would skip the posts
    /// in between, when a relay stopped at its `limit` (`relayHitLimit`)
    /// and there may be more. Those posts come back with the pages. With no
    /// answer at all (offline) the kept posts stay.
    static func idsToDrop(snapshot: [FeedNote], oldestFetched: Date?, fetchedIds: Set<String>,
                          relayHitLimit: Bool) -> Set<String> {
        guard relayHitLimit, let oldestFetched else { return [] }
        return Set(snapshot.filter { $0.createdAt < oldestFetched && !fetchedIds.contains($0.id) }.map(\.id))
    }

    /// One file per profile under `directory`, with the last few in memory.
    /// Main thread for reads (small files, read once per open); writes go
    /// to a background queue.
    final class Store {
        static let shared = Store(directory: Store.defaultDirectory)

        private let directory: URL?
        private var memory: [String: [FeedNote]] = [:]
        private var order: [String] = []
        private let writeQueue = DispatchQueue(label: "ProfileNotesSnapshot.write", qos: .utility)

        init(directory: URL?) {
            self.directory = directory
        }

        static var defaultDirectory: URL? {
            guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
            // Inside the app's own Caches folder, which AppDataWipe empties
            // on the Mac outside the sandbox too.
            return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "HavenApp", isDirectory: true)
                .appendingPathComponent("ProfileNotes", isDirectory: true)
        }

        func notes(for pubkey: String) -> [FeedNote] {
            if let hit = memory[pubkey] {
                touch(pubkey)
                return hit
            }
            guard let file = file(for: pubkey), let data = try? Data(contentsOf: file),
                  let notes = try? JSONDecoder().decode([FeedNote].self, from: data) else { return [] }
            remember(pubkey, notes)
            return notes
        }

        func save(_ notes: [FeedNote], for pubkey: String) {
            let kept = ProfileNotesSnapshot.trimmed(notes, owner: pubkey)
            guard !kept.isEmpty, memory[pubkey]?.map(\.id) != kept.map(\.id) else { return }
            remember(pubkey, kept)
            guard let file = file(for: pubkey), let directory else { return }
            writeQueue.async {
                guard let data = try? JSONEncoder().encode(kept) else { return }
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
        }

        /// Waits for writes in flight (tests).
        func flushWrites() { writeQueue.sync {} }

        /// Forgets what is in memory, as a relaunch would (tests).
        func dropMemory() {
            memory.removeAll()
            order.removeAll()
        }

        private func file(for pubkey: String) -> URL? {
            // A pubkey is 64 hex characters; anything else is no file name.
            guard pubkey.count == 64, pubkey.allSatisfy(\.isHexDigit) else { return nil }
            return directory?.appendingPathComponent("\(pubkey.lowercased()).json")
        }

        private func remember(_ pubkey: String, _ notes: [FeedNote]) {
            memory[pubkey] = notes
            touch(pubkey)
            while order.count > ProfileNotesSnapshot.memoryLimit {
                memory.removeValue(forKey: order.removeFirst())
            }
        }

        private func touch(_ pubkey: String) {
            order.removeAll { $0 == pubkey }
            order.append(pubkey)
        }
    }
}
