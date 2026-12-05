import Foundation

/// A value read for one account, kept with that account so a switch never
/// shows it for the next one (V-A8: followers, their red dot and "followed
/// you" lines showed the account left until the next read). Android twin:
/// VaultVisitMark.kt (#3068).
struct AccountOwned<Value> {
    /// The account's hex key, as read.
    let owner: String
    let value: Value

    init(owner: String, value: Value) {
        self.owner = owner.lowercased()
        self.value = value
    }

    /// The value when it was read for `account`; nil for any other account.
    func value(for account: String) -> Value? {
        owner == account.lowercased() ? value : nil
    }
}
