import Foundation

/// Why a message's link card shows nothing of the post it links to: the same
/// check and words as a quote in the feed (`QuotedNoteView`).
enum MessageLinkHide {
    static let blocked = "Quote from someone you blocked"
    static let muted = "Quote hidden by your mute list"

    /// The words shown instead of the post, or nil when the card may show it.
    /// Before the post is here (`post` nil) the link's own author and id are
    /// judged; once it is, the post itself, whatever the link claimed.
    static func words(ref: MessageLinks.Ref, post: MessageLinkPost?, blocked people: Set<String>, mutes: MuteList,
                      mutesPost: (MessageLinkPost) -> Bool) -> String? {
        if let post {
            guard BlockedPeople.showsQuote(author: post.pubkey, kind: post.kind, tags: post.tags, blocked: people) else { return blocked }
            return mutesPost(post) ? muted : nil
        }
        if let author = ref.author, BlockedPeople.isBlocked(author, in: people) { return blocked }
        return mutes.threads.contains(ref.id) ? muted : nil
    }
}
