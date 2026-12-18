import Foundation

/// A note that quotes one of your posts, whether or not it tags you with
/// `p`. Primal Web quotes with only `["e", <your note>, "", "mention"]` and
/// noStrudel with only `["q", <your note>]`; the engine keeps those for the
/// account whose post they quote (haven-go inbox_quotes.go), and the Vault
/// shows them as "quoted your note".
enum QuoteOfMine {
    /// The ids `tags` quote: `q` tags, and on a kind 1 note `e` tags marked
    /// "mention" (NIP-10). A reply's `e` tag is not a quote.
    static func quotedIds(kind: Int, tags: [[String]]) -> [String] {
        tags.compactMap { tag in
            guard tag.count >= 2, !tag[1].isEmpty else { return nil }
            if tag[0] == "q" { return tag[1] }
            if kind == 1, tag[0] == "e", tag.count >= 4, tag[3] == "mention" { return tag[1] }
            return nil
        }
    }

    /// Whether the note quotes a post `isMine` says is yours.
    static func quotes(kind: Int, tags: [[String]], isMine: (String) -> Bool) -> Bool {
        quotedIds(kind: kind, tags: tags).contains(where: isMine)
    }
}
