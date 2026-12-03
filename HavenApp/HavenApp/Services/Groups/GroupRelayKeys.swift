import Foundation

/// The group relays the active account may sign in to (NIP-42): the relays
/// of the groups it is in (its kind 10009, and joins made here) and of a
/// join it asked for right now. `NostrService.relayAuthPolicy` adds them to
/// the account's own lists, so `RelayAuthResponder` answers their AUTH the
/// same way it does for Your relays: by itself with a key in the app, by
/// "Sign in now" with a bunker, never for a read-only account.
///
/// Lock-guarded, because the policy is built off the main actor.
enum GroupRelayKeys {
    private static let lock = NSLock()
    private static var account = ""
    private static var keys = Set<String>()

    /// The keys (`RelayStatusBook.key`) for `account`. Another account's keys never count.
    static func current(for account: String) -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        return account == self.account ? keys : []
    }

    /// Replaces the set; true when it changed.
    @discardableResult
    static func set(_ urls: [String], account: String) -> Bool {
        let next = Set(urls.map(RelayStatusBook.key).filter { !$0.isEmpty })
        lock.lock(); defer { lock.unlock() }
        guard next != keys || account != self.account else { return false }
        keys = next
        self.account = account
        return true
    }
}
