import Foundation

/// The DM history on disk, one JSON file per account (`dm_cache_<key>.json`).
///
/// The format is unchanged — an array of `DMConversation` — so a cache written
/// by any earlier build loads as it is. What changed is when the work runs:
/// encoding and writing happen on `DMCacheWriter`'s queue, coalesced, and the
/// launch decode happens off the main thread. Both used to run on main, the
/// whole history for every message, so the stutter grew with the history.
enum DMCacheFile {
    /// Every message is written: there is no cap. The inbox has no paged
    /// "load older" fetch, so a message cut from this file would not come back.
    static func encode(_ conversations: [DMConversation]) throws -> Data {
        try JSONEncoder().encode(conversations)
    }

    /// nil when it is not a chat file; never throws at the caller.
    static func decode(_ data: Data) -> [DMConversation]? {
        try? JSONDecoder().decode([DMConversation].self, from: data)
    }

    enum Loaded {
        case missing
        case chats([DMConversation])
        /// There, but it can't be read (yet): the phone hasn't been unlocked
        /// since it started, say. Not empty: nothing may be saved over it.
        case unreadable
        /// Damaged, and now out of the way of the next save (`asideURL`).
        case setAside
    }

    /// Reads the cache at `url`. One that won't decode is moved aside: the
    /// history in it may still be recoverable by hand. `beforeSettingAside`
    /// runs first, so a kill in between only repeats it.
    static func load(_ url: URL, now: Date = Date(), fileManager: FileManager = .default,
                     beforeSettingAside: () -> Void = {}) -> Loaded {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return (error as? CocoaError)?.code == .fileReadNoSuchFile ? .missing : .unreadable
        }
        if let conversations = decode(data) { return .chats(conversations) }
        beforeSettingAside()
        do {
            try fileManager.moveItem(at: url, to: asideURL(for: url, at: now))
            return .setAside
        } catch {
            return .unreadable
        }
    }

    /// `dm_cache_<key>.json` → `dm_cache_<key>.unreadable-<unix time>.json`,
    /// beside it. Never the name a save writes to.
    static func asideURL(for url: URL, at date: Date) -> URL {
        let stem = url.deletingPathExtension().lastPathComponent
        return url.deletingLastPathComponent()
            .appendingPathComponent("\(stem).unreadable-\(Int(date.timeIntervalSince1970)).json")
    }

    /// The cache as loaded, plus whatever reached memory while it was being
    /// read (a send, or a message from the relay). Nothing from either side is
    /// dropped: messages are unioned by id and the cached copy wins a tie.
    /// Unread is added only for messages the cache did not already hold — a
    /// re-delivered message is not new, so it cannot come back unread.
    static func merge(loaded: [DMConversation], live: [DMConversation]) -> [DMConversation] {
        var result = loaded
        // Saved by a build that kept same-second messages as they arrived.
        for i in result.indices { DMMessageOrder.settleTies(&result[i].messages) }
        guard !live.isEmpty else { return result }
        var index = Dictionary(uniqueKeysWithValues: loaded.enumerated().map { ($1.id, $0) })
        for conversation in live {
            guard let at = index[conversation.id] else {
                index[conversation.id] = result.count
                result.append(conversation)
                continue
            }
            var known = Set(result[at].messages.map(\.id))
            var messages = result[at].messages
            var newIncoming = 0
            for message in conversation.messages where known.insert(message.id).inserted {
                messages.append(message)
                if !message.isFromMe { newIncoming += 1 }
            }
            messages.sort(by: DMMessageOrder.isBefore)
            result[at].messages = messages
            result[at].unreadCount += min(conversation.unreadCount, newIncoming)
        }
        return result
    }
}

/// Writes files on one background queue, coalesced per file: however many
/// saves arrive within `delay`, each file is encoded and written once, with
/// the newest snapshot. Callers hand over a value snapshot and return at once.
final class DMCacheWriter: @unchecked Sendable {
    typealias Encode = @Sendable () throws -> Data
    typealias Write = @Sendable (Data, URL) throws -> Void

    private let queue = DispatchQueue(label: "com.haven.dm-cache-writer", qos: .userInitiated)
    private let delay: TimeInterval
    private let write: Write
    // Touched only on `queue`.
    private var pending: [URL: Encode] = [:]
    private var order: [URL] = []
    private var flushScheduled = false
    /// Accounts deleted from this device (`DMAccountFiles.key`): nothing more is written for them.
    private var deleted: Set<String> = []

    init(delay: TimeInterval = 1.0, write: @escaping Write) {
        self.delay = delay
        self.write = write
    }

    /// Replaces any save of `url` not yet written. Each file keeps its own
    /// snapshot, so a save for the account just left still lands in its file.
    func schedule(_ url: URL, encode: @escaping Encode) {
        queue.async {
            guard !self.isDeleted(url) else { return }
            if self.pending.updateValue(encode, forKey: url) == nil {
                self.order.append(url)
            }
            guard !self.flushScheduled else { return }
            self.flushScheduled = true
            self.queue.asyncAfter(deadline: .now() + self.delay) { self.flushPending() }
        }
    }

    /// Write everything pending now, without waiting for the delay.
    func flush() {
        queue.async { self.flushPending() }
    }

    /// Write everything pending and return when it is on disk. Blocks the
    /// caller (GCD may run it on the calling thread): app exit only.
    func flushAndWait() {
        queue.sync { self.flushPending() }
    }

    /// Writes everything pending, then runs `work` on the same queue — a read
    /// of a file can never overtake a save of it.
    func flushThen(_ work: @escaping @Sendable () -> Void) {
        queue.async {
            self.flushPending()
            work()
        }
    }

    /// Delete Account: drops the saves of `keys`' files still waiting, runs
    /// `delete`, and refuses later ones, so a message that was being opened
    /// (or the account switch that follows) can't write them again.
    func forget(_ keys: Set<String>, delete: @escaping @Sendable () -> Void) {
        queue.async {
            self.deleted.formUnion(keys)
            self.order.removeAll(where: self.isDeleted)
            self.pending = self.pending.filter { !self.isDeleted($0.key) }
            delete()
        }
    }

    /// The account is on this device (again): its files are written.
    func allow(_ key: String) {
        queue.async { self.deleted.remove(key) }
    }

    private func isDeleted(_ url: URL) -> Bool {
        DMAccountFiles.key(file: url.lastPathComponent).map(deleted.contains) ?? false
    }

    private func flushPending() {
        flushScheduled = false
        let urls = order
        let jobs = pending
        order.removeAll()
        pending.removeAll()
        for url in urls {
            guard let encode = jobs[url], let data = try? encode() else { continue }
            try? write(data, url)
        }
    }
}
