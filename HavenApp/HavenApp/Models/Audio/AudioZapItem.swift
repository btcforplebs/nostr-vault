import Foundation

/// What an Audio zap is about (Audio plan B8): the song or the podcast
/// show/episode the zap names next to the person it pays, so clients that
/// count zaps per item can find it.
///
/// - Song on Nostr: `["a","kind:pubkey:d"]` (NIP-57 allows `a`).
/// - Podcast: NIP-73 `["i","podcast:item:guid:…",hint]` + `["k","podcast:item:guid"]`.
///   NIP-57 lists only `e`/`a`/`k` as targets; `i` is what Fountain sends
///   and receivers ignore tags they don't know (design §2).
/// - A comment's zap also names the comment with `e`.
///
/// A Wavlake catalog song has no Nostr address, so its zap names only the artist.
/// Android twin: `data/audio/AudioZapItem.kt` with the same rules.
struct AudioZapItem: Hashable, Sendable {
    var target: AudioCommentTarget?
    /// The comment being zapped, when the zap is for a commenter.
    var commentId: String?

    init(target: AudioCommentTarget? = nil, commentId: String? = nil) {
        self.target = target
        self.commentId = commentId.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The tags added to the kind 9734 zap request, after `p`/`relays`/`amount`
    /// and before `lnurl`. The comment's `e` is passed as ZapService's note id.
    var tags: [[String]] {
        switch target {
        case .track(let address)?: return [["a", address]]
        case .podcast(let id, let hint)?: return id.tags(hint: hint)
        case nil: return []
        }
    }

    /// The key that keeps a second tap from paying twice for the same thing
    /// (`ZapPendingGuard`): the comment, else the item and who is paid, so the people a song's
    /// zap is split between don't count as repeats of each other.
    func pendingItem(paying pubkey: String) -> String? {
        if commentId != nil { return nil }
        return target.map { "\($0.tagName):\($0.value)|\(pubkey.lowercased())" }
    }
}

/// The tags of a kind 9734 zap request, in the order ZapService has always
/// sent them: `p`, `relays`, `amount`, `e`, `a` (stream/article), item tags, `lnurl`.
enum ZapRequestTags {
    static func build(recipient: String, relays: [String], amountMsat: Int, noteId: String,
                      addressTag: String?, addressRelay: String, itemTags: [[String]], lnurl: String) -> [[String]] {
        var tags: [[String]] = [
            ["p", recipient],
            ["relays"] + relays,
            ["amount", String(amountMsat)],
        ]
        if !noteId.isEmpty { tags.append(["e", noteId]) }
        if let addressTag, !addressTag.isEmpty { tags.append(["a", addressTag, addressRelay]) }
        // An item `a` never doubles a stream's own `a`.
        let present = Set(tags.compactMap { $0.count > 1 ? $0[0] + "\u{0}" + $0[1] : nil })
        for tag in itemTags where tag.count > 1 && !present.contains(tag[0] + "\u{0}" + tag[1]) {
            tags.append(tag)
        }
        // Strip the internal "lnurl:" sentinel (LUD-06) from the tag.
        let value = lnurl.lowercased().hasPrefix("lnurl:") ? String(lnurl.dropFirst(6)) : lnurl
        tags.append(["lnurl", value])
        return tags
    }
}

/// Who an Audio zap pays.
enum AudioZapRecipient {
    /// The hex key of an npub a feed names for its podcaster, when the npub
    /// is well formed. A claim by the feed, never verified (design §2).
    static func podcasterHex(npub: String?) -> String? {
        guard let npub, Bech32.hasValidChecksum(npub), let r = Bech32.decode(npub),
              r.hrp == "npub", r.data.count == 32 else { return nil }
        return r.hexString
    }
}
