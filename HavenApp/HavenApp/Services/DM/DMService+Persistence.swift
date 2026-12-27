import Foundation
import Combine

extension DMService {
    /// Reads this account's DM cache off the main thread, then hands it to
    /// main. Until then saves and gift wraps wait (`cacheLoaded`). The read
    /// queues behind any save still pending, so it always sees the newest file.
    /// `again`: the file couldn't be read before; what arrived since is kept.
    func loadConversations(again: Bool = false) {
        let fileURL = cacheFileURL()
        let legacyURL = legacyCacheFileURL()
        let unreadableURL = besideCache("dm_unreadable_v2")
        let oldUnreadableURL = besideCache("dm_unreadable")
        let refusedURL = besideCache("dm_refused")
        cacheLoadGeneration &+= 1
        let load = cacheLoadGeneration
        cacheLoaded = false
        if !again {
            pendingNIP04.removeAll()
            if savedChatsWait { savedChatsWait = false }
        }
        let account = loadedAccountPubkey
        if let key = DMAccountFiles.key(account: loadedAccountPubkey) { cacheWriter.allow(key) }

        cacheWriter.flushThen { [weak self] in
            // Legacy migration: the old shared cache contained messages from ALL accounts.
            // Instead of moving the entire file (which mixes accounts), delete it and let
            // each account re-fetch its own messages from relays on next connect.
            if !FileManager.default.fileExists(atPath: fileURL.path),
               FileManager.default.fileExists(atPath: legacyURL.path) {
                try? FileManager.default.removeItem(at: legacyURL)
            }

            var unreadable: [String] = []
            if let data = try? Data(contentsOf: unreadableURL),
               let ids = try? JSONDecoder().decode([String].self, from: data) {
                unreadable = ids
            }
            // The first list also holds messages that only came without an
            // inner id (DMRumor): dropped, so each is tried once more.
            try? FileManager.default.removeItem(at: oldUnreadableURL)

            var refused: [NostrEvent] = []
            if let data = try? Data(contentsOf: refusedURL),
               let events = try? JSONDecoder().decode([NostrEvent].self, from: data) {
                refused = events
            }

            var loaded: [DMConversation] = []
            var repeats = Set<String>()
            var damaged = false
            switch DMCacheFile.load(fileURL, beforeSettingAside: {
                // Every message is needed again, also from relays read to the
                // end, and every wrap that was put away unopened, a repeat's too.
                DMRelayMark.forgetAll(account: account)
                try? FileManager.default.removeItem(at: unreadableURL)
            }) {
            case .missing: break
            case .chats(let chats):
                // A cache written before PrivateFile is left out of backups now;
                // its file protection follows on the next save.
                PrivateFile.excludeFromBackup(fileURL)
                loaded = chats
                repeats = DMRepeatCleanup.run(&loaded)
            case .unreadable:
                // `cacheLoaded` stays false, so nothing is saved over it.
                Task { @MainActor [weak self] in self?.loadAgainSoon(load: load) }
                return
            case .setAside:
                damaged = true
                unreadable = []
            }

            Task { @MainActor [weak self] in
                self?.applyLoadedCache(loaded, unreadable: unreadable, repeats: repeats, refused: refused, load: load)
                if damaged { self?.readRelaysInFull(load: load) }
            }
        }
    }

    /// The file is there and can't be read yet: tried again until it can.
    private func loadAgainSoon(load: UInt64) {
        guard load == cacheLoadGeneration else { return }
        if !savedChatsWait { savedChatsWait = true }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, load == self.cacheLoadGeneration, !self.cacheLoaded else { return }
            self.loadConversations(again: true)
        }
    }

    /// The chat file was damaged and set aside: a read already under way asks
    /// only for the newest, so it is dropped with the mark it would save.
    private func readRelaysInFull(load: UInt64) {
        guard load == cacheLoadGeneration else { return }
        DMRelayMark.forgetAll(account: loadedAccountPubkey)
        backfillTried[loadedAccountPubkey] = nil
        readProgress = DMReadProgress()
        for event in pendingGiftWraps + pendingNIP04 { readProgress.queued(event.id) }
        // None under way: the next fetch is due at once, with no mark left.
        guard !externalClients.isEmpty else { return }
        externalCatchUp = nil
        for client in externalClients { client.disconnect() }
        externalClients.removeAll()
        closeSignedInReads()
        fetchFromExternalRelays()
    }

    /// On main: the cache joins whatever arrived while it was read.
    private func applyLoadedCache(_ loaded: [DMConversation], unreadable: [String], repeats: Set<String>,
                                  refused: [NostrEvent], load: UInt64) {
        // A newer load (an account switch) owns `conversations` now.
        guard load == cacheLoadGeneration else { return }

        unreadableGiftWrapIds.formUnion(unreadable)
        unreadableGiftWrapIds.formUnion(repeats)
        seenGiftWrapIds.formUnion(unreadableGiftWrapIds)

        let arrived = conversations
        conversations = DMCacheFile.merge(loaded: loaded, live: arrived)

        // Seed seenGiftWrapIds from cached messages to prevent duplicates on reconnect
        var known = Set<String>()
        for conversation in conversations {
            for message in conversation.messages {
                known.insert(message.id)
            }
            // The wraps reactions came in, so a launch does not open them again.
            known.formUnion(conversation.reactionWrapIds)
        }
        seenGiftWrapIds.formUnion(known)
        cacheLoaded = true
        if savedChatsWait { savedChatsWait = false }

        if !arrived.isEmpty { sortConversations() }
        if cacheSaveWanted || !arrived.isEmpty || !repeats.isEmpty {
            cacheSaveWanted = false
            saveConversations()
            saveUnreadableGiftWrapIds()
        }
        let settledIds = known.union(unreadableGiftWrapIds)
        resumeGiftWrapsAfterCacheLoad(known: settledIds)
        resumeRefused(refused, known: settledIds)
        let heldNIP04 = pendingNIP04
        pendingNIP04.removeAll()
        for event in heldNIP04 { handleIncomingNIP04(event) }
    }

    func saveUnreadableGiftWrapIds() {
        guard cacheLoaded else { cacheSaveWanted = true; return }
        let ids = Array(unreadableGiftWrapIds)
        cacheWriter.schedule(besideCache("dm_unreadable_v2")) { try JSONEncoder().encode(ids) }
    }

    /// Still encrypted, as the relay sent them. Only once the cache has
    /// loaded: nothing is refused before that.
    func saveRefusedEvents() {
        let events = Array(refusedEvents.values)
        cacheWriter.schedule(besideCache("dm_refused")) { try JSONEncoder().encode(events) }
    }

    /// Beside the conversation cache, same per-account suffix.
    private func besideCache(_ stem: String) -> URL {
        let cache = cacheFileURL()
        let name = cache.lastPathComponent.replacingOccurrences(of: "dm_cache", with: stem)
        return cache.deletingLastPathComponent().appendingPathComponent(name)
    }

    /// Called for every message, read and send. Takes a snapshot (a copy on
    /// write, nothing is encoded here) and leaves encoding and the write to
    /// `cacheWriter`, which coalesces a burst into one write per file.
    func saveConversations() {
        // The file holds history not in memory yet; writing now would cut it.
        guard cacheLoaded else { cacheSaveWanted = true; return }
        let snapshot = conversations
        cacheWriter.schedule(cacheFileURL()) { try DMCacheFile.encode(snapshot) }
    }

    /// A sent message's outcome for `account` while another account is
    /// loaded: read, changed and written on the cache writer's queue, after any
    /// save of that file still pending, so it never overtakes or loses one.
    func setSendStateInCache(_ messageId: String, in conversation: String, account: String,
                             state: DMSendState?, failure: String?) {
        let url = cacheFileURL(forPubkey: account)
        cacheWriter.flushThen {
            // Damaged: left for that account's own load, which asks the relays again.
            guard let data = try? Data(contentsOf: url), var saved = DMCacheFile.decode(data),
                  let c = saved.firstIndex(where: { $0.id == conversation }),
                  let m = saved[c].messages.firstIndex(where: { $0.id == messageId }) else { return }
            saved[c].messages[m].sendState = state
            saved[c].messages[m].sendFailure = failure
            guard let data = try? DMCacheFile.encode(saved) else { return }
            try? PrivateFile.write(data, to: url)
        }
    }

    private func cacheFileURL(forPubkey pubkey: String? = nil) -> URL {
        guard let havenDir = Self.havenDir else {
            return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Haven")
        }
        // The writer creates the folder; this runs on main for every save.
        let key = pubkey ?? loadedAccountPubkey
        let suffix = key.isEmpty ? "owner" : String(key.prefix(16))
        return havenDir.appendingPathComponent("dm_cache_\(suffix).json")
    }

    /// Application Support/Haven, looked up once: asking FileManager on every
    /// save (each DM opened) cost ~0.1 ms of main thread a call in the
    /// sandbox, ~0.25 s over a 2,400-message catch-up (Mac perf 2026-12-09).
    static let havenDir: URL? = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
        .appendingPathComponent("Haven", isDirectory: true)

    private func legacyCacheFileURL() -> URL {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Haven")
        }
        let havenDir = appSupport.appendingPathComponent("Haven", isDirectory: true)
        return havenDir.appendingPathComponent("dm_cache.json")
    }
}
