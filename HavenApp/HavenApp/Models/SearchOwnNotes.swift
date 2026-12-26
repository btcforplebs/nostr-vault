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

    /// Everyone else's notes in rank order, cut to `limit`. Yours go before
    /// the cut: ranked first and dropped after it, a few hundred matching
    /// posts of your own left nothing on the page (search audit 1).
    static func ranked<N>(_ items: [N], accounts: Set<String>, follows: Set<String>, wot: Set<String>,
                          limit: Int, pubkey: (N) -> String, createdAt: (N) -> Date,
                          id: (N) -> String) -> [N] {
        let others = drop(items, accounts: accounts, pubkey: pubkey)
        return Array(GlobalSearchRanking.rankNotes(others, own: [], follows: follows, wot: wot,
                                                   pubkey: pubkey, createdAt: createdAt, id: id)
            .prefix(limit))
    }

    /// Ids of the notes your accounts wrote, for "N in your Vault": its
    /// search covers every account on this device.
    static func ids<N>(_ items: [N], by accounts: Set<String>, pubkey: (N) -> String, id: (N) -> String) -> Set<String> {
        guard !accounts.isEmpty else { return [] }
        let mine = Set(accounts.map { $0.lowercased() })
        return Set(items.filter { mine.contains(pubkey($0).lowercased()) }.map(id))
    }
}
