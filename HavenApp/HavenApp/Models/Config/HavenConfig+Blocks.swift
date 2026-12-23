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
        let current = blockedNpubsPerAccount[account] ?? []
        guard let hex = Self.blockKey(npub), !current.contains(where: { Self.blockKey($0) == hex }) else { return false }
        setBlocks(current + [npub], of: account)
        editUnpublished(account) { waiting in
            waiting.block(hex)
        }
        return true
    }

    /// Unblocks `npub` for `account`. False when it wasn't blocked publicly.
    mutating func unblock(_ npub: String, for account: String) -> Bool {
        let current = publicBlocks(of: account)
        guard let hex = Self.blockKey(npub), current.contains(where: { Self.blockKey($0) == hex }) else { return false }
        setBlocks(current.filter { Self.blockKey($0) != hex }, of: account)
        editUnpublished(account) { waiting in
            waiting.unblock(hex)
        }
        return true
    }

    /// `account`'s newest published list has `published` (npubs) in its public
    /// tags, signed at `signedAt`: they become this device's blocks, with
    /// unsent changes kept on top. A list older than the last one read is
    /// ignored. Returns what changed.
    mutating func applyPublishedBlocks(_ published: [String], signedAt: Int64, for account: String) -> (saved: Bool, shown: Bool) {
        let lastRead = blockedNpubsLastSyncTimestamp[account] ?? 0
        guard signedAt >= lastRead else { return (false, false) }
        let waitingBefore = unpublishedBlocksPerAccount[account]
        let hexes = published.compactMap(Self.blockKey)
        editUnpublished(account) { $0.settle(with: Set(hexes)) }
        let blocks = (unpublishedBlocksPerAccount[account] ?? UnpublishedBlocks()).applied(to: hexes).compactMap(Self.npub)
        let shown = Set(blockedNpubsPerAccount[account] ?? []) != Set(blocks)
        if shown { setBlocks(blocks, of: account) }
        // Read even when it changed nothing: an older copy from another relay
        // must not undo a change this one settled.
        blockedNpubsLastSyncTimestamp[account] = signedAt
        return (shown || signedAt != lastRead || waitingBefore != unpublishedBlocksPerAccount[account], shown)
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
