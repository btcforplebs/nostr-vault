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

    /// Profile files kept on disk per account; the least recently saved
    /// or opened go first.
    static let diskLimit = 100

    /// One file per profile in a folder per account (`root/<account>/`),
    /// at most `diskLimit` of them, with the last few in memory. Main
    /// thread for reads (small files, read once per open); writes, trims
    /// and file dates go to a background queue.
    final class Store {
        private let root: URL?
        private let account: () -> String?
        private let diskLimit: Int
        private var memory: [String: [FeedNote]] = [:]
        private var order: [String] = []
        private var memoryAccount: String?
        private var removedLegacyFiles = false
        private let writeQueue = DispatchQueue(label: "ProfileNotesSnapshot.write", qos: .utility)

        /// `account` names the signed-in account (64 hex); with none, or
        /// anything else, nothing is read or written.
        init(root: URL?, account: @escaping () -> String?, diskLimit: Int = ProfileNotesSnapshot.diskLimit) {
            self.root = root
            self.account = account
            self.diskLimit = diskLimit
        }

        static var defaultRoot: URL? {
            guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
            // Inside the app's own Caches folder, which AppDataWipe empties
            // on the Mac outside the sandbox too.
            return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "HavenApp", isDirectory: true)
                .appendingPathComponent("ProfileNotes", isDirectory: true)
        }

        func notes(for pubkey: String) -> [FeedNote] {
            guard let me = currentAccount() else { return [] }
            if let hit = memory[pubkey] {
                touch(pubkey)
                return hit
            }
            guard let file = file(for: pubkey, account: me), let data = try? Data(contentsOf: file),
                  let notes = try? JSONDecoder().decode([FeedNote].self, from: data) else { return [] }
            remember(pubkey, notes)
            // Opening counts as use, so a profile read often is not trimmed.
            writeQueue.async { try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path) }
            return notes
        }

        func save(_ notes: [FeedNote], for pubkey: String) {
            guard let me = currentAccount() else { return }
            let kept = ProfileNotesSnapshot.trimmed(notes, owner: pubkey)
            guard !kept.isEmpty, memory[pubkey]?.map(\.id) != kept.map(\.id) else { return }
            remember(pubkey, kept)
            guard let root, let file = file(for: pubkey, account: me) else { return }
            let folder = file.deletingLastPathComponent()
            let removeLegacy = !removedLegacyFiles
            removedLegacyFiles = true
            let limit = diskLimit
            writeQueue.async {
                if removeLegacy { Self.removeLegacyFiles(in: root) }
                guard let data = try? JSONEncoder().encode(kept) else { return }
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                Self.trim(folder, keeping: limit)
            }
        }

        /// Waits for writes in flight (tests).
        func flushWrites() { writeQueue.sync {} }

        /// Forgets what is in memory, as a relaunch would (tests).
        func dropMemory() {
            memory.removeAll()
            order.removeAll()
        }

        /// Before 3.3.4 (105) every account shared one folder: the files
        /// sitting straight in `root` are from then. Folders are accounts.
        static func removeLegacyFiles(in root: URL) {
            let fm = FileManager.default
            guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return }
            for item in items where item.pathExtension == "json" { try? fm.removeItem(at: item) }
        }

        /// Keeps the `limit` most recently used files in `folder`.
        static func trim(_ folder: URL, keeping limit: Int) {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]),
                  files.count > limit else { return }
            func used(_ url: URL) -> Date {
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            }
            let oldestFirst = files.map { ($0, used($0)) }
                .sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.lastPathComponent < $1.0.lastPathComponent }
            for (file, _) in oldestFirst.prefix(files.count - limit) { try? fm.removeItem(at: file) }
        }

        /// The signed-in account, lowercased; switching drops the memory
        /// of the account before.
        private func currentAccount() -> String? {
            guard let raw = account(), Self.isPubkey(raw) else { return nil }
            let me = raw.lowercased()
            if me != memoryAccount {
                dropMemory()
                memoryAccount = me
            }
            return me
        }

        private static func isPubkey(_ value: String) -> Bool {
            value.count == 64 && value.allSatisfy(\.isHexDigit)
        }

        private func file(for pubkey: String, account: String) -> URL? {
            // A pubkey is 64 hex characters; anything else is no file name.
            guard Self.isPubkey(pubkey) else { return nil }
            return root?.appendingPathComponent(account, isDirectory: true)
                .appendingPathComponent("\(pubkey.lowercased()).json")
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
