import Foundation

/// Groups rebuild A4: joins and leaves made here are written into the
/// account's kind 10009, so other clients and the account's other devices
/// see them. Android twin: GroupService.kt's list write.
///
/// Each write first reads the newest list from the account's relays
/// (`publishMergedList`) and writes nothing when they don't answer, so it
/// never replaces a list it hasn't seen. It then adds or removes one `group`
/// tag per change on that list's own tags, keeping everything else (other
/// clients' entries, `r` tags) exactly as it was.
///
/// A private or closed group goes in the list's encrypted content (NIP-51's
/// private part, NIP-44 to yourself), never in the public tags
/// (`GroupList10009.edit`). The content is only re-sealed when that part
/// changes, and never written when it couldn't be opened here.
extension GroupService {
    /// A private or closed group, by the 39000 this app holds for it.
    func isHiddenGroup(_ ref: GroupRef) -> Bool {
        states[ref]?.info.map { $0.isPrivate || $0.isClosed } ?? false
    }

    /// Writes this device's pending joins and leaves, and moves any public
    /// entry for a private or closed group into the private part. A failed
    /// write keeps them (the rows still show) and the next list read tries again.
    func writeList() {
        guard canSign else { return }
        if listWriting { listWriteAgain = true; return }
        let me = account, gen = generation
        let store = GroupListStore.load(account: me)
        let joins = store.joins, leaves = store.leaves
        let hidden = Set(states.keys.filter(isHiddenGroup))
        let moves = publishedList.map { GroupList10009.listsHidden($0.tags, hidden: hidden.contains) } ?? false
        guard !joins.isEmpty || !leaves.isEmpty || moves else { return }
        let config = ConfigService.shared.config
        let npub = config.activeAccountNpub.isEmpty ? config.ownerNpub : config.activeAccountNpub
        listWriting = true
        Task { @MainActor [weak self] in
            var written: [[String]]?
            let event = await NostrService.shared.publishMergedList(
                kind: GroupKinds.simpleGroupsList, author: me, signAsNpub: npub, skipIfUnchanged: true
            ) { published in
                let tags = published?.tags ?? [], content = published?.content ?? ""
                let out = await GroupList10009.rewritten(
                    tags: tags, content: content, joins: joins, leaves: Set(leaves), hidden: hidden.contains,
                    decrypt: { try await MuteListStore.decryptToSelf($0, me: me, nip04: $1) },
                    encrypt: { try await MuteListStore.encryptToSelf($0, me: me, nip04: false) })
                written = out.privateTags
                return (out.tags, out.content)
            }
            guard let self else { return }
            self.listWriting = false
            let again = self.listWriteAgain
            self.listWriteAgain = false
            if let event, gen == self.generation, me == self.account { self.listWritten(event, privateTags: written) }
            if again { self.writeList() }
        }
    }

    /// A 39000 just showed `ref` is private or closed: if the published list
    /// names it in its public tags, write the list again to move it.
    func hiddenGroupSeen(_ ref: GroupRef) {
        guard listLoaded, let published = publishedList,
              GroupList10009.listsHidden(published.tags, hidden: { $0 == ref }) else { return }
        writeList()
    }

    /// The list's private part as tags: [] when there is none, nil when it
    /// can't be opened on this device.
    static func privateGroupTags(_ content: String, author: String) async -> [[String]]? {
        await GroupList10009.openPrivate(content) { try await MuteListStore.decryptToSelf($0, me: author, nip04: $1) }
    }

    /// Every group `wire` names, public tags first, then its private part.
    /// When the private part couldn't be opened, the groups shown before
    /// stay (a signer that is away for a moment must not empty the list).
    func listEntries(_ wire: GroupWireEvent, privateTags: [[String]]?, held: [GroupList10009.Entry]) -> [GroupList10009.Entry] {
        let shown = GroupList10009.entries(tags: wire.tags + (privateTags ?? []), allowLoopbackWS: Self.allowLoopback)
        guard privateTags == nil, !wire.content.isEmpty else { return shown }
        let have = Set(shown.map(\.ref))
        return shown + held.filter { !have.contains($0.ref) }
    }

    /// Takes the list just written (or found already up to date) as the
    /// published one: the joins and leaves it now has are done.
    private func listWritten(_ event: NostrEvent, privateTags: [[String]]?) {
        let wire = GroupWireEvent(id: event.id, pubkey: event.pubkey, createdAt: Int(event.created_at),
                                  kind: event.kind, tags: event.tags, content: event.content)
        let candidates = [wire] + (publishedList.map { [$0] } ?? [])
        guard GroupList10009.newest(candidates, author: account) == wire else { return }
        publishedList = wire
        var store = GroupListStore.load(account: account)
        store.remote = listEntries(wire, privateTags: privateTags, held: store.remote)
        GroupListStore.save(store, account: account)
        apply(store.shown)
    }
}
