import Foundation

/// Groups rebuild A4: joins and leaves made here are written into the
/// account's kind 10009, so other clients and the account's other devices
/// see them. Android twin: GroupService.kt's list write.
///
/// Each write first reads the newest list from the account's relays
/// (`publishMergedList`) and writes nothing when they don't answer, so it
/// never replaces a list it hasn't seen. It then adds or removes one `group`
/// tag per change on that list's own tags, keeping everything else (other
/// clients' entries, `r` tags, the content) exactly as it was.
extension GroupService {
    /// Writes this device's pending joins and leaves. A failed write keeps
    /// them (the rows still show) and the next list read tries again.
    func writeList() {
        guard canSign else { return }
        if listWriting { listWriteAgain = true; return }
        let me = account, gen = generation
        let store = GroupListStore.load(account: me)
        let joins = store.joins, leaves = store.leaves
        guard !joins.isEmpty || !leaves.isEmpty else { return }
        let config = ConfigService.shared.config
        let npub = config.activeAccountNpub.isEmpty ? config.ownerNpub : config.activeAccountNpub
        listWriting = true
        Task { @MainActor [weak self] in
            let event = await NostrService.shared.publishMergedList(
                kind: GroupKinds.simpleGroupsList, author: me, signAsNpub: npub, skipIfUnchanged: true
            ) { published in
                var tags = published?.tags ?? []
                for entry in joins { tags = GroupList10009.adding(entry, to: tags) }
                for ref in leaves { tags = GroupList10009.removing(ref, from: tags) }
                return (tags, published?.content ?? "")
            }
            guard let self else { return }
            self.listWriting = false
            let again = self.listWriteAgain
            self.listWriteAgain = false
            if let event, gen == self.generation, me == self.account { self.listWritten(event) }
            if again { self.writeList() }
        }
    }

    /// Takes the list just written (or found already up to date) as the
    /// published one: the joins and leaves it now has are done.
    private func listWritten(_ event: NostrEvent) {
        let wire = GroupWireEvent(id: event.id, pubkey: event.pubkey, createdAt: Int(event.created_at),
                                  kind: event.kind, tags: event.tags, content: event.content)
        let candidates = [wire] + (publishedList.map { [$0] } ?? [])
        guard GroupList10009.newest(candidates, author: account) == wire else { return }
        publishedList = wire
        var store = GroupListStore.load(account: account)
        store.remote = GroupList10009.entries(of: wire, allowLoopbackWS: Self.allowLoopback)
        GroupListStore.save(store, account: account)
        apply(store.shown)
    }
}
