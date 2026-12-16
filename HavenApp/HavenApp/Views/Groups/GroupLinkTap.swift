import Foundation

/// A group link tapped inside a post, a reply or a message (Logen 12-16:
/// "click on a link from a post and enter the group"): the group's preview,
/// whose one Join tap joins and opens the chat. Every link `GroupLink` reads
/// counts: `https://<site>/g/<token>`, `nostrvault://group?ref=…` and a
/// `nostr:naddr1…` of a kind 39000. Before this, the web link opened the
/// web page, the app link asked "Open in another app?" first, and the naddr
/// was pushed as a note that never loads.
@MainActor
enum GroupLinkTap {
    /// true when `url` was a group link and its preview is showing.
    static func open(_ url: URL) -> Bool {
        guard let link = GroupLink.parse(url: url, allowLoopbackWS: GroupService.allowLoopback) else { return false }
        GroupPreviewInbox.shared.open(link)
        return true
    }
}
