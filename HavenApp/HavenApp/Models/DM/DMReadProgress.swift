import Foundation

/// The DM reads under way, one per relay and kind of DM, and when each may
/// move its relay's mark (`DMRelayMark`): when the relay answered all of its
/// REQs, back to its oldest message (`DMPageWalk`), and every message it sent was opened, can never be opened, or was
/// refused by the signer (kept on disk, `DMService+SignerWaiting`).
///
/// A message still waiting (the app is not in front, no answer from the
/// signer, no key, the cache not loaded) may exist nowhere else: a mark saved
/// past it would mean it is never asked for again.
///
/// Free of app types so `MediaLogicTests` compiles it.
struct DMReadProgress {
    struct Read: Equatable {
        fileprivate(set) var id = 0
        let account: String
        let relay: String
        let kind: DMRelayMark.Kind
        /// The mark to save.
        let startedAt: Int64
        /// The mark this read started from, 0 for none.
        let previous: Int64
        fileprivate(set) var subIds: Set<String>
        fileprivate var unanswered: Set<String>
        fileprivate var unopened: Set<String> = []
        fileprivate var reported = false

        init(account: String, relay: String, kind: DMRelayMark.Kind, startedAt: Int64, previous: Int64, subIds: Set<String>) {
            self.account = account
            self.relay = relay
            self.kind = kind
            self.startedAt = startedAt
            self.previous = previous
            self.subIds = subIds
            unanswered = subIds
        }

        fileprivate var isDone: Bool { unanswered.isEmpty && unopened.isEmpty }
    }

    private var reads: [Read] = []
    private var lastId = 0
    /// Messages on their way to be opened, or waiting to be.
    private var unopened: Set<String> = []
    /// Refused by the signer: waiting for the inbox's Retry, not for a read.
    private var refused: Set<String> = []

    /// A new read takes the place of the relay's last one of this kind.
    mutating func begin(_ read: Read) {
        lastId += 1
        var read = read
        read.id = lastId
        let key = DMReadAuth.relayKey(read.relay)
        reads.removeAll { $0.account == read.account && $0.kind == read.kind && DMReadAuth.relayKey($0.relay) == key }
        reads.append(read)
    }

    /// The message goes to be opened.
    mutating func queued(_ id: String) {
        if !refused.contains(id) { unopened.insert(id) }
    }

    /// The relay sent this message for this REQ. Call it after `queued`.
    mutating func arrived(_ id: String, subId: String) {
        guard unopened.contains(id), let i = index(subId) else { return }
        reads[i].unopened.insert(id)
    }

    /// `older` asks this relay for the page before `subId`'s. Call it before
    /// `answered(subId:)`, so the read stays open until its last page.
    mutating func continues(_ subId: String, with older: String) {
        guard let i = index(subId) else { return }
        reads[i].subIds.insert(older)
        reads[i].unanswered.insert(older)
    }

    // These return the reads that are done now, each once.

    /// EOSE.
    mutating func answered(subId: String) -> [Read] {
        guard let i = index(subId) else { return [] }
        reads[i].unanswered.remove(subId)
        return takeDone()
    }

    /// Opened, already in the inbox, or never going to open.
    mutating func opened(_ ids: Set<String>) -> [Read] {
        unopened.subtract(ids)
        for i in reads.indices { reads[i].unopened.subtract(ids) }
        return takeDone()
    }

    mutating func signerRefused(_ id: String) -> [Read] {
        refused.insert(id)
        return opened([id])
    }

    /// The relay closed the REQ for a sign-in. Some do that after an EOSE
    /// that only meant "nothing you may see": then the REQ is unanswered
    /// again. Returns the read when it was already done, to undo its mark.
    mutating func closedForAuth(subId: String) -> Read? {
        guard let i = index(subId) else { return nil }
        reads[i].unanswered.insert(subId)
        guard reads[i].reported else { return nil }
        reads[i].reported = false
        return reads[i]
    }

    /// Not replaced, reset or closed for a sign-in since it was returned.
    func isStillDone(_ read: Read) -> Bool {
        reads.contains { $0.id == read.id && $0.reported }
    }

    private func index(_ subId: String) -> Int? {
        reads.firstIndex { $0.subIds.contains(subId) }
    }

    private mutating func takeDone() -> [Read] {
        var done: [Read] = []
        for i in reads.indices where reads[i].isDone && !reads[i].reported {
            reads[i].reported = true
            done.append(reads[i])
        }
        return done
    }
}
