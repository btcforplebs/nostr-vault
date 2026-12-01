import Foundation

/// What a saved quote draft knows about the note it quotes, from the draft's
/// own saved tags, so a resumed quote stays a quote even before (or without)
/// the quoted note loading. Pure, so MediaLogicTests checks it.
/// Reply twin: `DraftReplyParent`. Android twin: `Draft.kt` (keeps unknown
/// tags, so `quote-k` survives a round trip there).
enum DraftQuote {
    /// Draft-only tag holding the quoted note's kind. The NIP-18 `q` tag has
    /// no room for it, and the draft's own `k` is the kind being written.
    /// Never published: posting builds its tags afresh.
    static let kindTag = "quote-k"

    /// The tags a draft saves for its quote.
    static func tags(id: String, pubkey: String, kind: Int, relayHint: String) -> [[String]] {
        [["q", id, relayHint, pubkey], [kindTag, String(kind)]]
    }

    /// The quoted note's kind: the saved `quote-k`, else 1 (drafts saved
    /// before it existed).
    static func kind(tags: [[String]]) -> Int {
        tags.first { $0.count >= 2 && $0[0] == kindTag }.flatMap { Int($0[1]) } ?? 1
    }

    /// A stand-in for the quoted note, so posting writes the same `q` tag
    /// and `nostr:nevent` as the real note would.
    static func standIn(quoteId: String?, quotePubkey: String?, tags: [[String]], createdAt: Date) -> FeedNote? {
        guard let id = quoteId, !id.isEmpty, let pubkey = quotePubkey, !pubkey.isEmpty else { return nil }
        return FeedNote(id: id, pubkey: pubkey, content: "", createdAt: createdAt, tags: [], kind: kind(tags: tags))
    }
}
