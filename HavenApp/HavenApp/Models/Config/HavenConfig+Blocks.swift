import Foundation

/// One account's public blocks on this device, and what of them the published
/// list doesn't show yet (`UnpublishedBlocks`). Every change is for the
/// account named; `blacklistedNpubs` mirrors the owner's only.
extension HavenConfig {
    static func blockKey(_ npub: String) -> String? {
        Bech32.decode(npub.trimmingCharacters(in: .whitespacesAndNewlines))?.hexString.lowercased()
    }

    private static func npub(_ hex: String) -> String? {
        Bech32.hexToData(hex).flatMap { Bech32.encode(hrp: "npub", data: $0) }
    }

    /// The people `account` blocks publicly. An owner from before each account
    /// had its own list has only `blacklistedNpubs`.
    func publicBlocks(of account: String) -> [String] {
        blockedNpubsPerAccount[account] ?? (account == ownerNpub ? blacklistedNpubs : [])
    }

    /// The owner's blocks out of the vault's block file. The vault has one
    /// list, so the file holds every account's: read back as it is, another
    /// account's blocks became the owner's, and went out with their list.
    func ownerBlocks(inVaultFile listed: [String]) -> [String] {
        if let own = blockedNpubsPerAccount[ownerNpub] { return own }
        let others = Set(blockedNpubsPerAccount.values.flatMap { $0 })
        return listed.filter { !others.contains($0) }
    }

    /// `publicBlocks` that may be published when the account has no list yet.
    func publishableBlocks(of account: String) -> [String] {
        let kept = unpublishedBlocksPerAccount[account]?.hereOnly ?? []
        return publicBlocks(of: account).filter { Self.blockKey($0).map { !kept.contains($0) } ?? false }
    }

    private mutating func setBlocks(_ npubs: [String], of account: String) {
        blockedNpubsPerAccount[account] = npubs
        // The Go backend's file reads the owner's from here.
        if account == ownerNpub { blacklistedNpubs = npubs }
    }

    private mutating func editUnpublished(_ account: String, _ edit: (inout UnpublishedBlocks) -> Void) {
        var waiting = unpublishedBlocksPerAccount[account] ?? UnpublishedBlocks()
        edit(&waiting)
        unpublishedBlocksPerAccount[account] = waiting.isEmpty ? nil : waiting
    }

    /// Blocks `npub` for `account`. False when it already was, or isn't one.
    mutating func block(_ npub: String, for account: String) -> Bool {
        let current = publicBlocks(of: account)
        guard let hex = Self.blockKey(npub), !current.contains(where: { Self.blockKey($0) == hex }) else { return false }
        // The first change on an old install: these were never matched with
        // the published list, so reading it back would drop them.
        let old = blockedNpubsPerAccount[account] == nil ? current.compactMap(Self.blockKey) : []
        setBlocks(current + [npub], of: account)
        editUnpublished(account) { waiting in
            old.forEach { waiting.keepHere($0) }
            waiting.block(hex)
        }
        return true
    }

    /// Unblocks `npub` for `account`. False when it wasn't blocked publicly.
    mutating func unblock(_ npub: String, for account: String) -> Bool {
        let current = publicBlocks(of: account)
        guard let hex = Self.blockKey(npub), current.contains(where: { Self.blockKey($0) == hex }) else { return false }
        let old = blockedNpubsPerAccount[account] == nil ? current.compactMap(Self.blockKey) : []
        setBlocks(current.filter { Self.blockKey($0) != hex }, of: account)
        editUnpublished(account) { waiting in
            old.forEach { waiting.keepHere($0) }
            waiting.unblock(hex)
        }
        return true
    }

    /// `people` (hex) are being blocked privately: no later change may send
    /// them as public blocks. An unsent one stays blocked here meanwhile.
    mutating func willBlockPrivately(_ people: Set<String>, for account: String) {
        editUnpublished(account) { waiting in
            for hex in people where waiting.blocked.contains(hex) { waiting.keepHere(hex) }
        }
    }

    /// `people` (hex) are in the published list's private part now, or were
    /// already: no longer public blocks of this device.
    mutating func didBlockPrivately(_ people: Set<String>, for account: String) {
        editUnpublished(account) { waiting in people.forEach { waiting.forget($0) } }
        let current = publicBlocks(of: account)
        let left = current.filter { Self.blockKey($0).map { !people.contains($0) } ?? true }
        if left.count != current.count { setBlocks(left, of: account) }
    }

    /// `account`'s newest published list has `published` (npubs) in its public
    /// tags, signed at `signedAt`: they become this device's blocks, with
    /// unsent changes kept on top. A list older than the last one read is
    /// ignored. `reachedRelays` false: this device signed it and no relay has
    /// it yet, so its changes stay unsent until `blocksAccepted`. Returns what changed.
    mutating func applyPublishedBlocks(_ published: [String], signedAt: Int64, reachedRelays: Bool = true, for account: String) -> (saved: Bool, shown: Bool) {
        let lastRead = blockedNpubsLastSyncTimestamp[account] ?? 0
        guard signedAt >= lastRead else { return (false, false) }
        let waitingBefore = unpublishedBlocksPerAccount[account]
        let hexes = published.compactMap(Self.blockKey)
        if reachedRelays { editUnpublished(account) { $0.settle(with: Set(hexes)) } }
        let blocks = (unpublishedBlocksPerAccount[account] ?? UnpublishedBlocks()).applied(to: hexes).compactMap(Self.npub)
        let shown = Set(blockedNpubsPerAccount[account] ?? []) != Set(blocks)
        if shown { setBlocks(blocks, of: account) }
        // Read even when it changed nothing: an older copy from another relay
        // must not undo a change this one settled.
        blockedNpubsLastSyncTimestamp[account] = signedAt
        return (shown || signedAt != lastRead || waitingBefore != unpublishedBlocksPerAccount[account], shown)
    }

    /// A relay took a list signed here with `published` (npubs) in its public
    /// tags: what it shows is sent now.
    mutating func blocksAccepted(_ published: [String], for account: String) {
        editUnpublished(account) { $0.settle(with: Set(published.compactMap(Self.blockKey))) }
    }

    /// Every relay refused the list that held these changes: unsent again,
    /// unless the person has changed their mind since.
    mutating func blocksRefused(added: Set<String>, removed: Set<String>, for account: String) {
        let now = Set(publicBlocks(of: account).compactMap(Self.blockKey))
        editUnpublished(account) { waiting in
            for hex in added.intersection(now) where !waiting.hereOnly.contains(hex) { waiting.block(hex) }
            for hex in removed.subtracting(now) { waiting.unblock(hex) }
        }
    }
}
