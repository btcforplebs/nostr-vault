import Foundation

/// What a Vault-list line shows besides its words: its pictures, videos and
/// YouTube links as small thumbnails, and one card for its first other link
/// (Logen 2026-12-15). Everything shown leaves the line's text.
extension VaultActivity {
    struct Media: Equatable {
        /// Pictures, GIFs, videos (by file or imeta) and YouTube links: in
        /// content order, then media named only in imeta.
        var items: [URL] = []
        /// The first link that is none of those: it gets a card.
        var link: URL? = nil
    }

    /// The line's media from a note's text and the URLs the feed already
    /// finds in it (`mediaURLs` includes imeta-only media). Audio is left in
    /// the words: a thumbnail can't show it.
    static func media(content: String, mediaURLs: [URL], linkURLs: [URL]) -> Media {
        // The media pattern can keep the comma or full stop after a URL with
        // a query ("a.gif?x=1,"): cut it, as the card pattern does, so the
        // thumbnail and the text agree and the link leaves the words.
        let files = mediaURLs.filter { !$0.isAudio }.map(trimmingEndPunctuation)
        let youTube = linkURLs.filter { YouTubeLink.videoId(from: $0) != nil }
        var seen = Set<String>()
        let found = (files + youTube).filter { seen.insert($0.absoluteString).inserted }
        // Content order; media named only in imeta goes last, in tag order.
        let place = { (url: URL) -> Int in
            content.range(of: url.absoluteString).map { content.distance(from: content.startIndex, to: $0.lowerBound) }
                ?? Int.max
        }
        let items = found.enumerated()
            .sorted { (place($0.element), $0.offset) < (place($1.element), $1.offset) }
            .map(\.element)
        let link = linkURLs.first { !seen.contains($0.absoluteString) && YouTubeLink.videoId(from: $0) == nil }
        return Media(items: items, link: link)
    }

    private static func trimmingEndPunctuation(_ url: URL) -> URL {
        let text = url.absoluteString
        let trimmed = String(text.reversed().drop { ".,;:!?'\"".contains($0) }.reversed())
        return trimmed == text ? url : URL(string: trimmed) ?? url
    }

    /// A thumbnail that stands for something to play: a video file (by its
    /// extension or its imeta `m video/…`) or a YouTube link. It gets a play
    /// mark, and a tap opens the post rather than a player.
    static func isPlayable(_ url: URL, tags: [[String]]) -> Bool {
        if url.isVideo || YouTubeLink.videoId(from: url) != nil { return true }
        let key = url.absoluteString
        return tags.contains { tag in
            tag.first == "imeta" && tag.contains("url \(key)")
                && tag.contains { $0.hasPrefix("m video/") }
        }
    }
}

extension VaultActivity.Event {
    /// The line's view of a note: its fields, media and card link.
    init(note: NostrEvent) {
        // Likes, zaps and reposts draw the note they point at, never their own content.
        let pointer = note.kind == VaultActivity.reactionKind || note.kind == VaultActivity.zapKind
            || VaultActivity.repostKinds.contains(note.kind)
        let media = pointer ? VaultActivity.Media()
            : VaultActivity.media(content: note.content, mediaURLs: note.mediaURLs, linkURLs: note.linkURLs)
        self.init(id: note.id, pubkey: note.pubkey, kind: note.kind, createdAt: note.created_at,
                  content: note.content, tags: note.tags, images: media.items, link: media.link,
                  receipt: note.kind == VaultActivity.zapKind ? note : nil)
    }
}
