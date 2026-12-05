import Foundation

/// Which Vault scopes (Articles, Highlights) have no older page left, per
/// account. A plain set of scopes carried an ended scope from one account to
/// the next: an answer for the account left landed after the switch and hid
/// the new account's Load older (V-A4). Android twin: per-account, per-scope
/// (#3081 / VaultListStates).
struct VaultOlderPages<Scope: Hashable> {
    private struct Key: Hashable {
        let account: String
        let scope: Scope
    }

    private var ended: Set<Key> = []

    func hasEnded(_ scope: Scope, account: String) -> Bool {
        ended.contains(Key(account: account.lowercased(), scope: scope))
    }

    mutating func end(_ scope: Scope, account: String) {
        ended.insert(Key(account: account.lowercased(), scope: scope))
    }

    /// A full refresh: every list is back to its first page.
    mutating func reset() { ended = [] }
}
