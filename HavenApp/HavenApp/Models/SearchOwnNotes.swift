import Foundation

/// The WoT page's global search leaves out notes written by any account on
/// this device: those are yours, and Vault search finds them (Logen
/// 2026-12-03). People are not touched, so your accounts still show in Users.
enum SearchOwnNotes {
    /// `items` without the ones whose author is in `accounts`. Keys are
    /// compared in lowercase hex, so a mixed-case key still matches.
    static func drop<N>(_ items: [N], accounts: Set<String>, pubkey: (N) -> String) -> [N] {
        guard !accounts.isEmpty else { return items }
        let mine = Set(accounts.map { $0.lowercased() })
        return items.filter { !mine.contains(pubkey($0).lowercased()) }
    }
}
