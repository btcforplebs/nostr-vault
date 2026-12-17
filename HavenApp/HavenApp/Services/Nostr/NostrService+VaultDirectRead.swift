import Foundation
#if os(iOS)
import UIKit
#endif

/// The Vault's rows straight from the on-device store (Logen 2026-11-14):
/// the engine runs in this process, so the read asks it directly
/// (QueryVaultC) instead of over the local relay socket. No port, TLS or log
/// line to wait for: a return or an account switch reads in tens of ms even
/// while iOS has the relay port closed. Live updates, and the Mac relay a
/// phone may read, stay on the socket.
///
/// The events go through the same path as the socket's (processEvent), so
/// the Vault lists, the news dot, the media viewer and the live list all read
/// them as before. When the store isn't ready (engine starting, import, a
/// stop) nothing happens here and the socket reads as it always did.
extension NostrService {
    /// Something landed in the store (a notify marker, an inbox line, a
    /// sync round): read it after `VaultStoreReadPlan.settle`, gathered with
    /// the others, and not while the app is in the background.
    func readVaultAfterChange(notifiedIds: [String]) {
        VaultStoreFollowUp.shared.ask(ids: notifiedIds) { [weak self] in self?.readVaultFromStore() }
    }

    /// Reads the active account's Vault events from the store: the whole
    /// window at most once a minute (VaultStoreReadPlan), so a note stored
    /// late shows too; in between only what is new, plus the notified events
    /// by id. One at a time; a call during a read runs once more after it.
    func readVaultFromStore() {
        let owner = activeHexPubkey.lowercased()
        guard !owner.isEmpty else { return }
        if vaultStoreReading {
            vaultStoreReadAgain = true
            return
        }
        vaultStoreReading = true
        let authors = VaultView.activitySources(ConfigService.shared).authors
        let filters = Self.vaultFilters(ownerHex: owner, authors: authors, since: nil)
        // Local, so processEvent never injects these back into the relay.
        let local = ConfigService.shared.config.nostrURL
        let generation = eventsResetGeneration
        let followUp = VaultStoreFollowUp.shared
        let readKey = VaultStoreReadPlan.key(owner: owner, generation: generation)
        let asked = Date()
        let rowFilters = VaultDirectRead.storeRead(filters, answeredBefore: true).first
        let idFilters = VaultStoreReadPlan.idFilters(rowFilters, ids: followUp.takeIds())
        let plan = followUp.plan.read(key: readKey, now: asked, newestHeld: events.first?.created_at,
                                      answered: vaultStoreAnswered == owner)
        if case .since(let since) = plan {
            readVaultSince(VaultStoreReadPlan.sinceFilters(rowFilters, since: since), ids: idFilters,
                           owner: owner, generation: generation, from: local)
            return
        }
        let passes = VaultDirectRead.storeRead(filters, answeredBefore: vaultStoreAnswered == owner)
        // Rows held from this account's last answer: ask only if the store
        // changed since (V-A12); an empty screen always reads whole.
        let holding = vaultStoreAnswered == owner && !events.isEmpty
        let firstKey = VaultStoreSince.key(owner: owner, generation: generation, filters: passes.first)
        let afterKey = VaultStoreSince.key(owner: owner, generation: generation, filters: passes.after)
        let firstIfNot = vaultStoreSince.ifNot(firstKey, holdingRows: holding)
        let afterIfNot = vaultStoreSince.ifNot(afterKey, holdingRows: holding)
        if vaultStoreAnswered != owner { RelayProcessManager.shared.startupMark("vault store asked") }

        Task.detached(priority: .userInitiated) { [weak self] in
            // Not ready while the engine starts: ask again every 20 ms rather
            // than wait for the "ready" log line (VaultDirectRead.retriesNotReady).
            let asked = Date()
            var answer = Self.queryVaultStore(filters: passes.first, ifNot: firstIfNot)
            while answer == nil {
                let booting = await MainActor.run { RelayProcessManager.shared.state == .booting }
                guard VaultDirectRead.retriesNotReady(booting: booting, waited: Date().timeIntervalSince(asked)) else { break }
                try? await Task.sleep(nanoseconds: VaultDirectRead.notReadyRetry)
                answer = Self.queryVaultStore(filters: passes.first, ifNot: firstIfNot)
            }
            if let rows = answer?.rows, rows.isEmpty == false { RelayProcessManager.startupMarkOffMain("vault store answered \(rows.count)") }
            guard let self else { return }
            guard let read = answer else {
                await MainActor.run { self.vaultStoreReadDone(account: nil) }
                return
            }
            let rows = read.rows
            // Nothing written since the rows on screen: no rows to take, no
            // sort on main, and the lists read below is skipped the same way.
            if read.unchanged {
                let current = await MainActor.run {
                    let current = generation == self.eventsResetGeneration && self.activeHexPubkey.lowercased() == owner
                    if current { VaultStoreFollowUp.shared.plan.wholeAnswered(key: readKey, at: asked) }
                    self.vaultStoreReadDone(account: current ? owner : nil)
                    return current
                }
                guard current else { return }
                await self.readVaultIds(idFilters, owner: owner, generation: generation, from: local)
                guard !passes.after.isEmpty else { return }
                await self.readVaultLists(passes.after, key: afterKey, ifNot: afterIfNot, owner: owner,
                                          generation: generation, from: local)
                return
            }
            await self.takeStoreRows(rows, owner: owner, generation: generation, from: local) { current in
                if current {
                    self.vaultStoreSince.took(firstKey, version: read.version)
                    VaultStoreFollowUp.shared.plan.wholeAnswered(key: readKey, at: asked)
                }
                self.vaultStoreReadDone(account: current ? owner : nil)
                if current, rows.isEmpty == false { RelayProcessManager.shared.startupMark("vault store read \(rows.count)") }
                // The notified events by id, then the follower lists after
                // the rows are up; they don't hold the list (the read is
                // done), and a miss here leaves them to the socket as before.
                guard current, !(passes.after.isEmpty && idFilters.isEmpty) else { return }
                Task.detached(priority: .utility) { [weak self] in
                    await self?.readVaultIds(idFilters, owner: owner, generation: generation, from: local)
                    guard !passes.after.isEmpty else { return }
                    await self?.readVaultLists(passes.after, key: afterKey, ifNot: afterIfNot, owner: owner,
                                               generation: generation, from: local)
                }
            }
        }
    }

    /// Between whole reads: only rows dated from `since` (VaultStoreReadPlan),
    /// then the notified events by id. Holds the list like a whole read.
    private func readVaultSince(_ filters: [[String: Any]], ids: [[String: Any]], owner: String,
                                generation: Int, from local: String) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let answer = Self.queryVaultStore(filters: filters)
            guard let self else { return }
            guard let read = answer else {
                await MainActor.run { self.vaultStoreReadDone(account: nil) }
                return
            }
            await self.takeStoreRows(read.rows, owner: owner, generation: generation, from: local) { current in
                self.vaultStoreReadDone(account: current ? owner : nil)
            }
            await self.readVaultIds(ids, owner: owner, generation: generation, from: local)
        }
    }

    /// The notified events by id, whatever their date (Logen 11-14: what a
    /// notification is about shows at once).
    private nonisolated func readVaultIds(_ filters: [[String: Any]], owner: String, generation: Int,
                                          from local: String) async {
        guard !filters.isEmpty, let read = Self.queryVaultStore(filters: filters), !read.rows.isEmpty else { return }
        await takeStoreRows(read.rows, owner: owner, generation: generation, from: local) { _ in }
    }

    /// The follower lists' read after the rows, skipped like them when the
    /// store is unchanged since the last lists answer (V-A12).
    private nonisolated func readVaultLists(_ filters: [[String: Any]], key: String, ifNot: String?, owner: String,
                                            generation: Int, from local: String) async {
        guard let read = Self.queryVaultStore(filters: filters, ifNot: ifNot), !read.unchanged else { return }
        let lists = read.rows
        await takeStoreRows(lists, owner: owner, generation: generation, from: local) { current in
            guard current else { return }
            self.vaultStoreSince.took(key, version: read.version)
            if !lists.isEmpty { RelayProcessManager.shared.startupMark("vault store lists \(lists.count)") }
        }
    }

    /// Store rows through the socket's path (processingQueue, processEvent),
    /// then published on main; done gets whether they still belong to the
    /// active account (a switch meanwhile: they were the old account's).
    /// Only new rows reach the list: flushEventBuffer adds, sorts and redraws
    /// when there are any. No second sort of every held event on main and no
    /// redraw for a read that brought nothing (the 12-05 freeze ran both on
    /// every read).
    private func takeStoreRows(_ rows: [[String: Any]], owner: String, generation: Int, from local: String,
                               done: @escaping @MainActor (Bool) -> Void) {
        processingQueue.async { [weak self] in
            guard let self else { return }
            for row in rows { self.processEvent(row, from: local) }
            if rows.isEmpty == false { RelayProcessManager.startupMarkOffMain("vault store rows taken \(rows.count)") }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let current = generation == self.eventsResetGeneration && self.activeHexPubkey.lowercased() == owner
                self.flushEventBuffer()
                done(current)
            }
        }
    }

    private func vaultStoreReadDone(account: String?) {
        if let account { vaultStoreAnswered = account }
        vaultStoreReading = false
        if vaultStoreReadAgain {
            vaultStoreReadAgain = false
            readVaultFromStore()
        }
    }

    /// The engine's answer as event dictionaries, newest first; nil when the
    /// store can't answer now (the caller's socket read covers it).
    nonisolated static func queryVaultStore(filters: [[String: Any]], ifNot: String? = nil) -> VaultStoreRead? {
        guard let request = VaultStoreRead.request(filters: filters, ifNot: ifNot) else { return nil }
        guard let ptr = request.withCString({ QueryVaultC(UnsafeMutablePointer(mutating: $0)) }) else { return nil }
        let answer = VaultStoreBytes.take(ptr)
        RelayProcessManager.startupMarkOffMain("vault store bytes \(answer.count / 1024) KB")
        return VaultStoreRead(answer)
    }

    /// One filter's events from the store, read and decoded off the main
    /// thread: another account's lines for the Vault chips. Nil when the
    /// store can't answer now (the caller reads over the socket instead).
    /// A few at a time (VaultStoreReadGate): an account switch starts
    /// several per account at once. A read whose task was cancelled while
    /// it waited is skipped.
    nonisolated static func storeEvents(filter: [String: Any]) async -> [NostrEvent]? {
        await storeEvents(filters: [filter])
    }

    /// `storeEvents` for several filters in one store read: one Go answer,
    /// one copy into Swift, one gate slot. The store runs each filter on
    /// the outbox and the inbox and answers each event once.
    nonisolated static func storeEvents(filters: [[String: Any]]) async -> [NostrEvent]? {
        guard let body = try? JSONSerialization.data(withJSONObject: ["filters": filters]),
              let request = String(data: body, encoding: .utf8) else { return nil }
        let answer: [NostrEvent]?? = await VaultStoreReadGate.shared.runUnlessCancelled {
            await Task.detached(priority: .userInitiated) { () -> [NostrEvent]? in
                guard let ptr = request.withCString({ QueryVaultC(UnsafeMutablePointer(mutating: $0)) }) else { return nil }
                return VaultStoreAnswer.events(VaultStoreBytes.take(ptr), as: NostrEvent.self)
            }.value
        }
        return answer ?? nil
    }

    /// The Vault chips' read: the store when it can answer, else the
    /// device's relay over the socket as before.
    func vaultAccountEvents(filter: [String: Any], from relays: [String]) async -> [NostrEvent] {
        if let events = await Self.storeEvents(filter: filter) { return events }
        return await fetchEvents(filter: filter, from: relays, includeLoopback: true)
    }

    /// Several of those reads for one account as ONE store read, answered
    /// per read (an event that matches two reads is in both, as when each
    /// was read alone). An account switch used to start 3 store reads per
    /// other account, each copied Go -> JSON -> C -> Swift, all at once
    /// (memory hunt 2026-12-17, the 132 crash). When the store can't
    /// answer, each read goes over the socket to its own relays as before.
    func vaultAccountEvents(reads: [(filter: [String: Any], from: [String])]) async -> [[NostrEvent]] {
        let filters = reads.map(\.filter)
        if let events = await Self.storeEvents(filters: filters) {
            return VaultAccountChips.split(events, by: filters,
                                           fields: { ($0.id, $0.pubkey, $0.kind, $0.tags) })
        }
        return await withTaskGroup(of: (Int, [NostrEvent]).self) { group in
            for (i, read) in reads.enumerated() {
                group.addTask { (i, await self.fetchEvents(filter: read.filter, from: read.from, includeLoopback: true)) }
            }
            var answers = Array(repeating: [NostrEvent](), count: reads.count)
            for await (i, events) in group { answers[i] = events }
            return answers
        }
    }

    /// Deletes the saved Vault screens of earlier builds, off the main thread.
    nonisolated static func removeOldVaultSnapshots() {
        guard let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Haven", isDirectory: true)
            .appendingPathComponent("vault-snapshots", isDirectory: true) else { return }
        DispatchQueue.global(qos: .utility).async {
            if FileManager.default.fileExists(atPath: folder.path) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }
}

/// The Vault's store reads after a change (VaultStoreReadPlan): gathers the
/// log triggers of `settle` seconds into one read, holds the notified ids
/// for it, and reads nothing while the app is in the background (the
/// return's read takes what waited).
@MainActor
final class VaultStoreFollowUp {
    static let shared = VaultStoreFollowUp()

    var plan = VaultStoreReadPlan()
    private var ids: [String] = []
    private var waiting: Task<Void, Never>?

    func ask(ids notified: [String], run: @escaping @MainActor () -> Void) {
        for id in notified where !ids.contains(id) && ids.count < VaultStoreReadPlan.maxIds { ids.append(id) }
        guard !Self.inBackground, waiting == nil else { return }
        waiting = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(VaultStoreReadPlan.settle * 1_000_000_000))
            guard let self else { return }
            self.waiting = nil
            guard !Self.inBackground else { return }
            run()
        }
    }

    /// The ids waiting for a read, handed to the read that starts now.
    func takeIds() -> [String] {
        defer { ids.removeAll() }
        return ids
    }

    static var inBackground: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }
}
