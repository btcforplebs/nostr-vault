import Foundation

/// One account's block changes made on this device that no published list
/// shows yet. The published list replaces this device's blocks whenever it is
/// read, so a change that couldn't be sent has to be put back on top of it.
/// Keys are lowercase hex.
struct UnpublishedBlocks: Codable, Equatable {
    /// Public blocks to send with the next change to the list.
    var blocked: Set<String> = []
    /// Unblocks to send with the next change to the list.
    var unblocked: Set<String> = []
    /// Blocked on this device and never sent as a public block: a person
    /// being moved to the private part, or one from the old single list,
    /// where whose block it was isn't known.
    var hereOnly: Set<String> = []

    var isEmpty: Bool { blocked.isEmpty && unblocked.isEmpty && hereOnly.isEmpty }

    mutating func block(_ hex: String) {
        forget(hex)
        blocked.insert(hex)
    }

    mutating func unblock(_ hex: String) {
        forget(hex)
        unblocked.insert(hex)
    }

    mutating func keepHere(_ hex: String) {
        forget(hex)
        hereOnly.insert(hex)
    }

    mutating func forget(_ hex: String) {
        blocked.remove(hex)
        unblocked.remove(hex)
        hereOnly.remove(hex)
    }

    /// Drops what `published`, the newest list, shows already.
    mutating func settle(with published: Set<String>) {
        blocked.subtract(published)
        hereOnly.subtract(published)
        unblocked.formIntersection(published)
    }

    /// The people blocked on this device once `published` is the newest list.
    func applied(to published: [String]) -> [String] {
        let shown = published.filter { !unblocked.contains($0) }
        return shown + blocked.union(hereOnly).subtracting(shown).sorted()
    }
}

/// What a public block or unblock changes in the list's public tags, with
/// what earlier changes left unsent. Pure; `publishMuteListChange` runs it.
struct PublicBlockEdit: Equatable {
    var add: Set<String>
    var remove: Set<String>
    /// Asked to be blocked publicly, but blocked in the private part: left
    /// out, so the block stays private.
    var alreadyPrivate: Set<String>

    /// `add` and `remove`: this change. `waiting`: what is still unsent.
    /// `sealed`: the people in the list's private part, nil when it couldn't
    /// be opened. Nil when this change can't go out: a person who may be
    /// blocked privately would become public. What is only waiting never
    /// stops a change that can go.
    static func plan(add: Set<String>, remove: Set<String>, waiting: UnpublishedBlocks, sealed: Set<String>?) -> PublicBlockEdit? {
        let wanted = add.union(waiting.blocked).subtracting(remove)
        // Taking a private block out is the unblock's own work; one that is
        // only waiting is left for a later tap.
        let out = remove.union(waiting.unblocked.subtracting(sealed ?? [])).subtracting(add)
        guard let sealed else {
            return add.isEmpty ? PublicBlockEdit(add: [], remove: out, alreadyPrivate: []) : nil
        }
        return PublicBlockEdit(add: wanted.subtracting(sealed), remove: out, alreadyPrivate: wanted.intersection(sealed))
    }
}
